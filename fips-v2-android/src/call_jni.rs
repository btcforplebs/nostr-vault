//! JNI for the call door (`com.nostrvault.fips.FipsBridge`), the same calls
//! and codes as `NvFipsCall*` in `c_api.rs`.

use jni::JNIEnv;
use jni::objects::{JClass, JString};
use jni::sys::{jboolean, jint, jstring};

fn jstr(env: &mut JNIEnv, s: &JString) -> Option<String> {
    env.get_string(s).ok().map(Into::into)
}

fn guarded<T>(fallback: T, f: impl FnOnce() -> T + std::panic::UnwindSafe) -> T {
    std::panic::catch_unwind(f).unwrap_or(fallback)
}

/// 0 or a negative code. Blocks up to 10 s: call off the main thread.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeCallAllow(
    mut env: JNIEnv,
    _class: JClass,
    npub: JString,
    call_id: JString,
    dial: jboolean,
) -> jint {
    let Some(npub) = jstr(&mut env, &npub) else { return crate::ERR_BAD_NPUB };
    let Some(call_id) = jstr(&mut env, &call_id) else { return crate::ERR_CONFIG };
    guarded(crate::ERR_START, move || match super::call_allow(&npub, &call_id, dial != 0) {
        Ok(()) => 0,
        Err(code) => code,
    })
}

/// The loopback UDP port (> 0), or a negative code.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeCallOpen(
    mut env: JNIEnv,
    _class: JClass,
    call_id: JString,
) -> jint {
    let Some(call_id) = jstr(&mut env, &call_id) else { return crate::ERR_CONFIG };
    guarded(crate::ERR_START, move || super::call_open(&call_id).map_or_else(|c| c, jint::from))
}

/// 0, also when the call was already gone. Blocks up to 10 s.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeCallRevoke(
    mut env: JNIEnv,
    _class: JClass,
    call_id: JString,
) -> jint {
    let Some(call_id) = jstr(&mut env, &call_id) else { return crate::ERR_CONFIG };
    guarded(crate::ERR_START, move || super::call_revoke(&call_id))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeCallsJSON(env: JNIEnv, _class: JClass) -> jstring {
    let s = guarded("{\"calls\":[]}".to_string(), super::calls_json);
    env.new_string(s).map(|s| s.into_raw()).unwrap_or(std::ptr::null_mut())
}
