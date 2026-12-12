//! Static-link shim for the Obadh engine's C ABI (version 4), macOS frontend.
//!
//! The engine (`obadh_engine`) owns and defines the entire FFI surface under its
//! `cabi` feature: see the vendored `include/obadh.h`. This crate adds nothing to
//! that surface; it exists only so the engine's `#[no_mangle]` C symbols land in a
//! **staticlib** (`.a`) the macOS xcframework can bundle. The engine itself builds
//! as `rlib`/`cdylib` only, so a downstream that needs a static archive must wrap
//! it, which is all this is.
//!
//! Why the table below is necessary: when a staticlib is produced, `rustc` and the
//! linker drop `#[no_mangle]` symbols that come from a *dependency* and are not
//! referenced by the root crate. Taking each symbol's address in a `#[used]`
//! static keeps the object that defines it, so the archive exports it. The table
//! lists exactly the symbols the Swift client calls.

use obadh_engine::cabi;

/// The engine C-ABI entry points the client links. Never called through: only the
/// presence of these addresses in a `#[used]` static matters, which is what keeps
/// the symbols in the staticlib.
#[repr(transparent)]
struct AbiSymbols([*const (); 16]);

// SAFETY: the elements are code addresses that are never dereferenced or mutated;
// the table is immutable and read by nothing. It is `Sync` trivially.
unsafe impl Sync for AbiSymbols {}

#[used]
static KEEP_ALIVE: AbiSymbols = AbiSymbols([
    // version
    cabi::obadh_abi_version as *const (),
    cabi::obadh_engine_version as *const (),
    // deterministic engine (a word's literal past the bound on its keys)
    cabi::obadh_engine_new as *const (),
    cabi::obadh_engine_free as *const (),
    cabi::obadh_transliterate as *const (),
    // sessionless
    cabi::obadh_transliterate_keys as *const (),
    cabi::obadh_smiley as *const (),
    // model
    cabi::obadh_model_open as *const (),
    cabi::obadh_model_free as *const (),
    cabi::obadh_model_fingerprint as *const (),
    cabi::obadh_model_part_status as *const (),
    cabi::obadh_model_detailed as *const (),
    cabi::obadh_model_frequency as *const (),
    // session
    cabi::obadh_session_new as *const (),
    cabi::obadh_session_free as *const (),
    cabi::obadh_session_rank as *const (),
]);
