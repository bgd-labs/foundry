//! Registration of constant-folded mapping slots as concrete Keccak preimages.
//!
//! With the optimizer on, solc folds the slot of a mapping entry at a constant key,
//! `keccak256(abi.encode(key, slot))`, into one `PUSH32`. The engine treats a constant slot as a
//! hash only when it knows a preimage, so the folded slot would otherwise count as a fixed slot
//! that a write through a symbolic key never reaches. A mapping entry that `setUp` wrote is such a
//! constant slot in the backend, and a read through a symbolic key only selects it with a known
//! preimage. Before a run, the mapping roots in the storage layout of each deployed contract are
//! hashed with every candidate key: the source literals, the addresses of the backend's accounts,
//! and the contract's `PUSH` immediates. A registered preimage is a real one, so registering adds
//! no unsoundness. The nested level of a nested mapping is a product over candidate keys, so it is
//! searched only when the run accesses a large constant slot that the contract's code pushes, or
//! compares a mapping entry rooted at one, as `values[7][9][id]` is at the folded `values[7][9]`,
//! with a write two levels deeper, and only the match is recorded.
//!
//! The nested search first takes the scoped keys: the literals of the sources that the contract and
//! the test import, and the immediates. When it misses or runs out of its budget, a second search
//! takes every source literal and the immediates, in ascending order, with a budget of its own.
//! Both budgets are per run, and the second one is shared by every constant slot of the run that
//! the first search did not settle, mapping entry or not. A slot that both searches run out on
//! leaves the run incomplete. A slot that the first search misses and the second one runs out on
//! stays a fixed slot, although it may be a mapping entry keyed by literals outside the scoped
//! keys: a write through symbolic keys is then not seen to reach it, and a property that such a
//! write violates passes, where a single search over every literal would leave the run incomplete.
//! This holds for slot constants written by hand and for slots the compiler folded alike, such as
//! one keyed by constants of a library source, which are no collected literals but may be literals
//! of another source. Constants that no candidate produces, such as ERC-1967 and ERC-7201 roots,
//! stay fixed slots. The EIP-1967 proxy slots are never searched, and each contract skips its own
//! ERC-7201 namespace members. An explicit Solidity layout base can be chosen to coincide with a
//! folded mapping entry and must still be searched.

use super::*;
use foundry_common::{
    constants::{EIP1967_ADMIN_SLOT, EIP1967_BEACON_SLOT, EIP1967_IMPLEMENTATION_SLOT},
    namespaced_storage::unscoped_type_id,
    slot_identifier::{ENCODING_INPLACE, ENCODING_MAPPING},
};
use foundry_compilers::{
    ArtifactId,
    artifacts::{Storage, StorageLayout, StorageType},
};
use foundry_evm::fuzz::strategies::LiteralsDictionary;
use std::borrow::Cow;

/// Maximum number of hashes that each of the two nested searches, with the scoped keys and with
/// every literal, spends per run on constant slots.
const MAX_NESTED_MAPPING_HASHES: usize = 1 << 18;

/// Maximum number of hashes that each of the two nested searches spends per run on the constant
/// roots of compared mapping chains, kept apart from [`MAX_NESTED_MAPPING_HASHES`] so that a root
/// cannot exhaust the search of constant slots. A walk hashes every pair of candidate keys, so this
/// covers one walk over about 1400 keys, such as those of an optimized OpenZeppelin Governor; the
/// roots compared in a run share it.
const MAX_ROOT_MAPPING_HASHES: usize = 1 << 21;

/// Maximum number of slots recorded for one in-place namespace member. The remaining slots of a
/// larger variable, such as a large fixed-size array, are still searched.
const MAX_NAMESPACE_SLOTS_PER_VARIABLE: u64 = 1 << 10;

/// Candidate keys and storage layouts of the deployed contracts, kept to resolve the nested level
/// of a folded mapping slot on demand.
#[derive(Default)]
pub(crate) struct FoldedSlots {
    contracts: Vec<FoldedContract>,
    /// Every collected source literal, sorted, for the best-effort nested search.
    literals: Vec<U256>,
    /// Slots already searched for a nested preimage.
    searched: HashSet<U256>,
    /// Mapping roots already searched for a nested preimage.
    searched_roots: HashSet<U256>,
    nested_hashes: usize,
    /// Hashes spent on compared mapping roots in this run.
    root_hashes: usize,
    /// Hashes spent in this run by the searches over every literal, of constant slots and of
    /// compared mapping roots. They have budgets of their own, so that they cannot starve the
    /// search of a later slot with the scoped keys.
    wide_nested_hashes: usize,
    wide_root_hashes: usize,
    /// Whether a registered contract declares a mapping nested three levels deep, the only kind
    /// whose entries can be rooted at a folded nested mapping root.
    has_three_level_mapping: bool,
}

struct FoldedContract {
    layout: Arc<StorageLayout>,
    /// Candidate keys of the nested search: the literals of the sources the contract and the test
    /// import, and the contract's `PUSH` immediates.
    keys: Vec<U256>,
    /// Whether `keys` leave out a source literal, so that the search over every literal can find
    /// more after a miss.
    scoped: bool,
    constants: HashSet<U256>,
    /// Fixed storage slots occupied by ERC-7201 namespace members.
    namespace_slots: HashSet<U256>,
}

impl FoldedSlots {
    /// Records the first-level mapping slots of every deployed contract with a known storage
    /// layout and keeps the layouts and candidate keys for the nested level.
    ///
    /// The first level takes the literals of every collected source: `setUp` may key an entry by a
    /// literal of any source the test harness uses. A folded nested slot only has keys that the
    /// compiler saw as constants, in the sources the contract imports, and a hand-written one most
    /// likely takes its keys from the test, so the nested search first takes the literals of those
    /// two import closures. Its cost grows with the square of the keys, and the literals of
    /// unrelated sources must not leave a run incomplete. Entries keyed by other literals are only
    /// found by the search over every literal, within its per-run budget that every slot the first
    /// search did not settle shares; an entry it does not reach stays a fixed slot. When the
    /// sources are unknown or the value limit truncated the literals, the nested search takes
    /// every literal.
    pub(crate) fn register(
        cx: &mut SymCx,
        executor: &ExecutorView<'_>,
        test: Address,
        deadline: Option<Instant>,
    ) -> Self {
        let mut folded = Self::default();
        let Some(known_contracts) = executor.known_contracts else { return folded };
        let maps = executor.literals.map(LiteralsDictionary::get);
        let literals = maps
            .map(|maps| {
                maps.words.values().flatten().map(|word| (*word).into()).collect::<HashSet<U256>>()
            })
            .unwrap_or_default();
        folded.literals = literals.iter().copied().collect();
        folded.literals.sort_unstable();
        // An artifact's source is relative to the project root and slash-separated, as the
        // literal maps key their sources.
        let closure_words = |id: &ArtifactId| maps?.closure_words(&id.source.to_string_lossy());
        let test_words = executor
            .backend
            .basic(test)
            .ok()
            .flatten()
            .and_then(|account| account.code)
            .and_then(|code| {
                known_contracts.find_by_deployed_code_exact(code.original_byte_slice())
            })
            .and_then(|(id, _)| closure_words(id));
        for &address in &executor.account_addresses {
            if let Ok(Some(account)) = executor.backend.basic(address)
                && let Some(code) = &account.code
                && !code.is_empty()
                && let Some((id, contract)) =
                    known_contracts.find_by_deployed_code_exact(code.original_byte_slice())
                && let Some(layout) = &contract.storage_layout
            {
                let constants = push_immediates(code.original_byte_slice()).collect::<HashSet<_>>();
                let (mut keys, scoped) = match (&test_words, closure_words(id)) {
                    (Some(test_words), Some(words)) => {
                        let keys = test_words
                            .iter()
                            .chain(&words)
                            .map(|&word| word.into())
                            .collect::<HashSet<U256>>();
                        let scoped = literals.iter().any(|literal| !keys.contains(literal));
                        (keys, scoped)
                    }
                    // Without the sources, keep every literal.
                    _ => (literals.clone(), false),
                };
                keys.extend(constants.iter().copied());
                let mut keys = keys.into_iter().collect::<Vec<_>>();
                keys.sort_unstable();
                // `setUp` often keys entries by deployed accounts, such as the test contract. A
                // folded nested slot only has constant keys, so the nested search skips them.
                let mut first_level_keys = folded.literals.clone();
                first_level_keys.extend(constants.iter().copied());
                first_level_keys.extend(
                    executor.account_addresses.iter().map(|&address| address_word(address)),
                );
                first_level_keys.sort_unstable();
                first_level_keys.dedup();
                for entry in &layout.storage {
                    if let Ok(slot) = entry.slot.parse::<U256>()
                        && !walk_mapping_slots(
                            cx,
                            layout,
                            slot,
                            &entry.storage_type,
                            &first_level_keys,
                            1,
                            &mut |cx, key, slot| {
                                (!past_deadline(deadline))
                                    .then(|| record_mapping_preimage(cx, key, slot))
                            },
                        )
                    {
                        return folded;
                    }
                }
                let namespace_slots = namespace_slots(layout);
                folded.has_three_level_mapping |= layout
                    .storage
                    .iter()
                    .any(|entry| has_nested_mapping(layout, &entry.storage_type, 3));
                folded.contracts.push(FoldedContract {
                    layout: layout.clone(),
                    keys,
                    scoped,
                    constants,
                    namespace_slots,
                });
            }
        }
        folded
    }

    /// Returns whether a registered contract declares a mapping nested three levels deep.
    pub(crate) const fn has_three_level_mapping(&self) -> bool {
        self.has_three_level_mapping
    }

    /// Records the preimage of `slot` when it is a folded entry of a nested mapping,
    /// `keccak(inner . keccak(outer . root))` plus a struct offset below `2^64`, of a contract
    /// whose code pushes `slot`. The code, not the storage account, decides the layout, so this
    /// also covers a proxy that delegates to the contract. Each constant slot is searched once, so
    /// a run that never accesses such a slot pays nothing for the key product. A `mapping_root`
    /// slot, the constant root of a compared mapping chain, is only searched in variables whose
    /// nested level holds a mapping. Returns `false` when both the search with the scoped keys and
    /// the search over every literal that follows it ran out of budget. When the scoped search
    /// completed without a match, the search over every literal ends silently.
    pub(crate) fn resolve_nested(
        &mut self,
        cx: &mut SymCx,
        slot: U256,
        mapping_root: bool,
        deadline: Option<Instant>,
    ) -> bool {
        // With an offset below `2^64`, a slot whose top 128 bits are all zeros or all ones, such
        // as solady's `_TOTAL_SUPPLY_SLOT` or `_OWNER_SLOT`, is `keccak(..) + offset` only for a
        // hash with at least 127 leading zero or one bits, so it is a fixed slot.
        let high = slot >> 128usize;
        if high.is_zero()
            || high == U256::MAX >> 128
            || is_eip1967_slot(slot)
            || self.searched.contains(&slot)
            || (mapping_root && self.searched_roots.contains(&slot))
            || cx.concrete_keccak_base(slot, STORAGE_LAYOUT_OFFSET_BITS).is_some()
        {
            return true;
        }
        let (hashes, wide_hashes, max_hashes) = if mapping_root {
            (&mut self.root_hashes, &mut self.wide_root_hashes, MAX_ROOT_MAPPING_HASHES)
        } else {
            (&mut self.nested_hashes, &mut self.wide_nested_hashes, MAX_NESTED_MAPPING_HASHES)
        };
        let pushers = || {
            self.contracts
                .iter()
                .filter(|c| c.constants.contains(&slot) && !c.namespace_slots.contains(&slot))
        };
        let scoped = pushers().map(|contract| (contract, Cow::Borrowed(contract.keys.as_slice())));
        let first = search_nested(cx, scoped, slot, mapping_root, hashes, max_hashes, deadline);
        let settled = match first {
            Some(true) => true,
            _ if *wide_hashes < max_hashes => {
                // Keys outside the scoped ones, of a slot constant written by hand or of a slot
                // folded from constants that no import closure holds. After a miss, only contracts
                // whose scoped keys leave out a literal can match. After the scoped search ran out,
                // every pushing contract is walked, and as the scoped keys are among these keys,
                // completing the walk settles the slot.
                let missed = first.is_some();
                let literals = &self.literals;
                let wide =
                    pushers().filter(|contract| !missed || contract.scoped).map(|contract| {
                        let mut keys = literals.clone();
                        keys.extend(contract.constants.iter().copied());
                        keys.sort_unstable();
                        keys.dedup();
                        (contract, Cow::Owned(keys))
                    });
                let second =
                    search_nested(cx, wide, slot, mapping_root, wide_hashes, max_hashes, deadline);
                missed || second.is_some()
            }
            _ => first.is_some(),
        };
        if !settled {
            return false;
        }
        if mapping_root { &mut self.searched_roots } else { &mut self.searched }.insert(slot);
        true
    }
}

/// Walks the nested level of each contract's mappings with the given candidate keys until a hash
/// lies within a struct offset below `slot`, and records that preimage. A `mapping_root` search
/// only walks variables whose nested level holds a mapping. Each hash counts against `hashes`, up
/// to `max_hashes`. Returns whether a preimage was found, or `None` when the budget or the
/// deadline ended the walk first.
fn search_nested<'a>(
    cx: &mut SymCx,
    contracts: impl Iterator<Item = (&'a FoldedContract, Cow<'a, [U256]>)>,
    slot: U256,
    mapping_root: bool,
    hashes: &mut usize,
    max_hashes: usize,
    deadline: Option<Instant>,
) -> Option<bool> {
    let max_offset = U256::ONE << STORAGE_LAYOUT_OFFSET_BITS;
    let mut found = false;
    for (contract, keys) in contracts {
        for entry in &contract.layout.storage {
            let Ok(root) = entry.slot.parse::<U256>() else { continue };
            if mapping_root && !has_nested_mapping(&contract.layout, &entry.storage_type, 3) {
                continue;
            }
            let completed = walk_mapping_slots(
                cx,
                &contract.layout,
                root,
                &entry.storage_type,
                &keys,
                2,
                &mut |cx, key, base| {
                    if *hashes >= max_hashes || past_deadline(deadline) {
                        return None;
                    }
                    *hashes += 1;
                    let (hash, bytes) = mapping_preimage(key, base);
                    if slot.wrapping_sub(hash) < max_offset {
                        record_preimage_bytes(cx, hash, &bytes);
                        found = true;
                        return None;
                    }
                    Some(hash)
                },
            );
            if found {
                return Some(true);
            }
            if !completed {
                return None;
            }
        }
    }
    Some(false)
}

/// Returns whether `slot` is an EIP-1967 proxy slot, `keccak256(label) - 1`. No storage layout
/// declares it, since proxies access it through a constant. A folded nested mapping entry equal to
/// it would need a near-preimage of the label's hash, which the preimage-resistance assumption
/// already excludes. Every call through a proxy reads the implementation slot and UUPS
/// implementations push it, so searching it would spend the nested budget on the contracts with the
/// most constants.
fn is_eip1967_slot(slot: U256) -> bool {
    [EIP1967_IMPLEMENTATION_SLOT, EIP1967_ADMIN_SLOT, EIP1967_BEACON_SLOT]
        .iter()
        .any(|known| U256::from_be_bytes(known.0) == slot)
}

/// Returns the slots occupied by ERC-7201 namespace members: every slot of an in-place variable, up
/// to [`MAX_NAMESPACE_SLOTS_PER_VARIABLE`], and the head slot of a mapping, dynamic array, `bytes`
/// or `string`. Entries hashed off a head slot are not declared slots.
fn namespace_slots(layout: &StorageLayout) -> HashSet<U256> {
    let mut slots = HashSet::default();
    for entry in &layout.storage {
        // Foundry scopes the type IDs of entries added from an ERC-7201 storage annotation.
        if unscoped_type_id(&entry.storage_type) == entry.storage_type {
            continue;
        }
        let Ok(slot) = entry.slot.parse::<U256>() else { continue };
        let words = layout
            .types
            .get(&entry.storage_type)
            .filter(|ty| ty.encoding == ENCODING_INPLACE)
            .and_then(|ty| ty.number_of_bytes.parse::<u64>().ok())
            .map_or(1, |bytes| bytes.div_ceil(32).clamp(1, MAX_NAMESPACE_SLOTS_PER_VARIABLE));
        for word in 0..words {
            slots.insert(slot.wrapping_add(U256::from(word)));
        }
    }
    slots
}

fn past_deadline(deadline: Option<Instant>) -> bool {
    deadline.is_some_and(|deadline| Instant::now() >= deadline)
}

/// Returns the right-aligned values of the `PUSH` immediates in `code`.
fn push_immediates(code: &[u8]) -> impl Iterator<Item = U256> {
    let mut pc = 0;
    std::iter::from_fn(move || {
        while let Some(&op) = code.get(pc) {
            pc += 1;
            if let opcode::PUSH1..=opcode::PUSH32 = op {
                let len = usize::from(op - opcode::PUSH1 + 1);
                let data = &code[pc..code.len().min(pc + len)];
                pc += len;
                return Some(U256::from_be_slice(data));
            }
        }
        None
    })
}

/// Calls `hash` for every candidate key that fits the key type of the mapping at `slot`, descending
/// into struct members and `levels - 1` nested mapping levels through the returned hash. Returns
/// `false` when `hash` stopped the walk.
fn walk_mapping_slots(
    cx: &mut SymCx,
    layout: &StorageLayout,
    slot: U256,
    type_id: &str,
    keys: &[U256],
    levels: usize,
    hash: &mut impl FnMut(&mut SymCx, U256, U256) -> Option<U256>,
) -> bool {
    let Some(ty) = layout.types.get(type_id) else { return true };
    if levels == 0 {
        return true;
    }
    if ty.encoding == ENCODING_MAPPING {
        let Some((key_ty, value_id)) =
            ty.key.as_deref().and_then(|key| layout.types.get(key)).zip(ty.value.as_deref())
        else {
            return true;
        };
        for &key in keys.iter().filter(|&&key| key_fits(key_ty, key)) {
            let Some(value_slot) = hash(cx, key, slot) else { return false };
            if !walk_mapping_slots(cx, layout, value_slot, value_id, keys, levels - 1, hash) {
                return false;
            }
        }
    } else if ty.encoding == ENCODING_INPLACE
        && let Some(members) = ty
            .other
            .get("members")
            .and_then(|members| serde_json::from_value::<Vec<Storage>>(members.clone()).ok())
    {
        for member in &members {
            if let Ok(offset) = member.slot.parse::<U256>() {
                let slot = slot.wrapping_add(offset);
                if !walk_mapping_slots(cx, layout, slot, &member.storage_type, keys, levels, hash) {
                    return false;
                }
            }
        }
    }
    true
}

/// Returns whether `key` is a value of the mapping key type `ty` as `abi.encode` pads it.
fn key_fits(ty: &StorageType, key: U256) -> bool {
    let Ok(bytes) = ty.number_of_bytes.parse::<usize>() else { return false };
    let bits = bytes * 8;
    if bits == 0 || bits > 256 || ty.label == "string" || ty.label == "bytes" {
        // Dynamic keys are hashed from their bytes, not from a padded word.
        false
    } else if ty.label.starts_with("int") {
        let magnitude = U256::ONE << (bits - 1);
        key < magnitude || key >= U256::ZERO.wrapping_sub(magnitude)
    } else if ty.label.starts_with("bytes") {
        key.trailing_zeros() >= 256 - bits
    } else {
        bits == 256 || key < U256::ONE << bits
    }
}

/// Returns `keccak(key . slot)` and its 64-byte preimage.
fn mapping_preimage(key: U256, slot: U256) -> (U256, [u8; 64]) {
    let mut bytes = [0u8; 64];
    bytes[..32].copy_from_slice(B256::from(key).as_slice());
    bytes[32..].copy_from_slice(B256::from(slot).as_slice());
    (keccak256(bytes).into(), bytes)
}

/// Records `keccak(key . slot)` with its preimage and returns the hash.
fn record_mapping_preimage(cx: &mut SymCx, key: U256, slot: U256) -> U256 {
    let (hash, bytes) = mapping_preimage(key, slot);
    record_preimage_bytes(cx, hash, &bytes);
    hash
}

fn record_preimage_bytes(cx: &mut SymCx, hash: U256, bytes: &[u8; 64]) {
    let preimage = bytes.iter().map(|&byte| SymExpr::constant(cx, U256::from(byte))).collect();
    cx.record_concrete_keccak_preimage(hash, preimage);
}

/// Returns whether `type_id` holds a mapping `depth` mapping levels deep, through struct members.
fn has_nested_mapping(layout: &StorageLayout, type_id: &str, depth: usize) -> bool {
    let Some(ty) = layout.types.get(type_id) else { return false };
    if ty.encoding == ENCODING_MAPPING {
        depth <= 1
            || ty.value.as_deref().is_some_and(|value| has_nested_mapping(layout, value, depth - 1))
    } else if ty.encoding == ENCODING_INPLACE
        && let Some(members) = ty
            .other
            .get("members")
            .and_then(|members| serde_json::from_value::<Vec<Storage>>(members.clone()).ok())
    {
        members.iter().any(|member| has_nested_mapping(layout, &member.storage_type, depth))
    } else {
        false
    }
}
