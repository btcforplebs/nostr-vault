//! JNI for `com.nostrvault.fips.FipsNodePipe`. Kotlin holds a number per pipe, never a pointer, so a late call on a
//! closed one finds nothing.

use std::collections::HashMap;
use std::os::fd::{FromRawFd, OwnedFd};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use jni::JNIEnv;
use jni::objects::{JClass, JString};
use jni::sys::{jboolean, jint, jlong};

use crate::Pipe;

type Pipes = HashMap<i64, Arc<Mutex<Pipe>>>;
static PIPES: Mutex<Option<Pipes>> = Mutex::new(None);
static NEXT: AtomicI64 = AtomicI64::new(1);

fn pipes() -> MutexGuard<'static, Option<Pipes>> {
    PIPES.lock().unwrap_or_else(|e| e.into_inner())
}

/// Runs `f` on pipe `id`, with no other pipe held up. `None` for a closed one. A panic must not cross JNI.
fn on<T>(id: jlong, f: impl FnOnce(&mut Pipe) -> T) -> Option<T> {
    let pipe = pipes().as_ref()?.get(&id)?.clone();
    catch_unwind(AssertUnwindSafe(|| f(&mut pipe.lock().unwrap_or_else(|e| e.into_inner())))).ok()
}

/// Takes `fd` over, also when it fails. 0 on failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsNodePipe_nativeOpen(
    mut env: JNIEnv,
    _class: JClass,
    fd: jint,
    address: JString,
) -> jlong {
    if fd < 0 {
        return 0;
    }
    // SAFETY: Kotlin detached it for us (ParcelFileDescriptor.detachFd).
    let fd = unsafe { OwnedFd::from_raw_fd(fd) };
    let Ok(address) = env.get_string(&address) else { return 0 };
    let Ok(address) = String::from(address).parse() else { return 0 };
    let Ok(Ok(pipe)) = catch_unwind(AssertUnwindSafe(|| Pipe::open(fd, address))) else { return 0 };
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    pipes().get_or_insert_default().insert(id, Arc::new(Mutex::new(pipe)));
    id
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsNodePipe_nativeServe(
    _env: JNIEnv,
    _class: JClass,
    id: jlong,
    port: jint,
    local: jint,
) -> jboolean {
    let (Ok(port), Ok(local)) = (u16::try_from(port), u16::try_from(local)) else { return 0 };
    on(id, |p| p.serve(port, local).is_ok()).unwrap_or(false).into()
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsNodePipe_nativeUnserve(_env: JNIEnv, _class: JClass, id: jlong, port: jint) {
    if let Ok(port) = u16::try_from(port) {
        on(id, |p| p.unserve(port));
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsNodePipe_nativeIsOpen(_env: JNIEnv, _class: JClass, id: jlong) -> jboolean {
    on(id, |p| !p.is_closed()).unwrap_or(false).into()
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_nostrvault_fips_FipsNodePipe_nativeClose(_env: JNIEnv, _class: JClass, id: jlong) {
    let pipe = pipes().as_mut().and_then(|p| p.remove(&id));
    let _ = catch_unwind(AssertUnwindSafe(|| drop(pipe)));
}
