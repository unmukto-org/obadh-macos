//! Static-link shim for the Obadh engine's C ABI (macOS frontend).
//!
//! The engine (`obadh_engine`) owns and defines the entire FFI surface under its
//! `cabi` feature — see the vendored `include/obadh.h` (ABI v3, 25 symbols). This
//! crate adds **nothing** to that surface; it exists only so the engine's
//! `#[no_mangle]` C symbols land in a **staticlib** (`.a`) the macOS xcframework
//! can bundle. The engine itself builds as `rlib`/`cdylib` only, so a downstream
//! that needs a static archive must wrap it, which is all this is.
//!
//! Why the shim below is necessary: when a staticlib is produced, `rustc` and the
//! linker drop `#[no_mangle]` symbols that come from a *dependency* and are not
//! referenced by the root crate. Taking each symbol's address in a `#[used]`
//! static forces the object that defines it to be retained, so the archive
//! exports the full ABI. Referencing even one symbol keeps the shared `cabi`
//! object, but naming each is explicit and robust to future codegen-unit changes.

use obadh_engine::cabi;

/// A table of the engine's C-ABI entry points. Never called through — only the
/// presence of these addresses in a `#[used]` static matters, which is what pins
/// the symbols into the staticlib. Keep this list in sync with `include/obadh.h`:
/// if the engine's ABI grows, add the new symbols here so the frontend can link
/// them (the count is asserted against the ABI version in a follow-up test).
#[repr(transparent)]
struct AbiSymbols([*const (); 25]);

// SAFETY: the elements are code addresses that are never dereferenced or mutated;
// the table is immutable and read by nothing. It is `Sync` trivially.
unsafe impl Sync for AbiSymbols {}

#[used]
static KEEP_ALIVE: AbiSymbols = AbiSymbols([
    // version / guards
    cabi::obadh_abi_version as *const (),
    cabi::obadh_engine_version as *const (),
    // deterministic engine
    cabi::obadh_engine_new as *const (),
    cabi::obadh_engine_free as *const (),
    cabi::obadh_transliterate as *const (),
    cabi::obadh_transliterate_lenient as *const (),
    // autocorrect
    cabi::obadh_autocorrect_open as *const (),
    cabi::obadh_autocorrect_free as *const (),
    cabi::obadh_autocorrect_fingerprint as *const (),
    cabi::obadh_autocorrect_load_transliteration as *const (),
    cabi::obadh_autocorrect_transliteration_fingerprint as *const (),
    cabi::obadh_autocorrect_word_frequency as *const (),
    cabi::obadh_autocorrect_suggest_detailed as *const (),
    cabi::obadh_compose_suggestions as *const (),
    cabi::obadh_autocorrect_word_alternatives as *const (),
    // autosuggest
    cabi::obadh_autosuggest_open as *const (),
    cabi::obadh_autosuggest_free as *const (),
    cabi::obadh_autosuggest_fingerprint as *const (),
    cabi::obadh_autosuggest_commit as *const (),
    cabi::obadh_autosuggest_suggest as *const (),
    cabi::obadh_autosuggest_suggest_for_context as *const (),
    cabi::obadh_autosuggest_clear_session as *const (),
    cabi::obadh_autosuggest_clear_personal as *const (),
    cabi::obadh_autosuggest_export_personal as *const (),
    cabi::obadh_autosuggest_import_personal as *const (),
]);
