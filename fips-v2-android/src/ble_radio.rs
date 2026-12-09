//! Bluetooth LE nearby lane (Android L6): upstream FIPS's BLE transport over a
//! radio the app drives (`transport::ble::io_radio`). Kotlin owns the
//! Bluetooth calls (advertise the FIPS service UUID with the L2CAP PSM, scan,
//! L2CAP channels); this file is the glue both ways:
//! - the engine's commands (listen, connect, advertise, scan, close) go to the
//!   app's `BleRadioJni` object through JNI;
//! - the app pushes what happened (accepted channel, dial result, advert seen,
//!   bytes read) into the bridge, and its writer threads pull outbound bytes.
//!
//! Off unless the app asks for it before start ([`set_wanted`]): only then does
//! the config carry a `ble` transport. Only the mesh key is ever exchanged on a
//! channel (the transport's own pubkey exchange), never the account key, and
//! the advert carries the service UUID and PSM, no name and no IP.

use std::sync::atomic::{AtomicBool, Ordering};

static WANTED: AtomicBool = AtomicBool::new(false);

/// Whether the next start carries a BLE transport. Set before `start`.
pub fn set_wanted(on: bool) {
    WANTED.store(on, Ordering::SeqCst);
}

/// The `transports.ble` block for the config, or nothing while BLE is off.
/// `ble0` is the adapter name the radio-bridge backends use in addresses;
/// `auto_connect` dials a peer once its advert and key exchange are seen.
pub(crate) fn yaml() -> &'static str {
    if WANTED.load(Ordering::SeqCst) { BLE_YAML } else { "" }
}

/// Channel and dial ids start at 1 again for each engine's bridge, while the
/// app's sockets outlive an engine. So every id the app sees carries the
/// bridge's generation in its top half: a socket left from an old engine can
/// never read, write or close the new engine's channel with the same number.
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
pub(crate) fn tag(generation: u32, id: i64) -> i64 {
    if id <= 0 || id > i64::from(u32::MAX) { 0 } else { (i64::from(generation) << 32) | id }
}

/// The generation and the bridge's own id from an id the app holds.
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
pub(crate) fn untag(tagged: i64) -> (u32, i64) {
    (u32::try_from(tagged >> 32).unwrap_or(0), tagged & i64::from(u32::MAX))
}

/// The next generation: 1..=i32::MAX, so a tagged id stays positive.
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
pub(crate) fn next_gen(generation: u32) -> u32 {
    if generation >= i32::MAX as u32 { 1 } else { generation + 1 }
}

const BLE_YAML: &str = "  ble:\n    adapter: \"ble0\"\n    auto_connect: true\n    max_connections: 7\n";

#[cfg(target_os = "android")]
pub(crate) use android::{arm, disarm};

#[cfg(target_os = "android")]
mod android {
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    use fips::transport::ble::addr::BleAddr;
    use fips::transport::ble::io_radio::{BleRadio, BleRadioBridge, BleRadioSlot};
    use jni::objects::{GlobalRef, JByteArray, JClass, JObject, JString, JValue};
    use jni::sys::{jboolean, jbyteArray, jint, jlong, JNI_FALSE, JNI_TRUE};
    use jni::{JNIEnv, JavaVM};

    /// The app's radio, kept across engine restarts.
    struct JniRadio {
        vm: JavaVM,
        obj: GlobalRef,
    }

    impl JniRadio {
        fn call(&self, name: &str, sig: &str, args: &[JValue]) -> Option<jni::objects::JValueOwned<'static>> {
            let mut env = self.vm.attach_current_thread_as_daemon().ok()?;
            match env.call_method(self.obj.as_obj(), name, sig, args) {
                Ok(v) => Some(unsafe { std::mem::transmute::<jni::objects::JValueOwned<'_>, jni::objects::JValueOwned<'static>>(v) }),
                Err(e) => {
                    let _ = env.exception_clear();
                    tracing::warn!("ble radio {name}: {e}");
                    None
                }
            }
        }

        fn call_void(&self, name: &str, sig: &str, args: &[JValue]) {
            let _ = self.call(name, sig, args);
        }
    }

    impl BleRadio for JniRadio {
        fn listen(&self) -> u16 {
            self.call("listen", "()I", &[]).and_then(|v| v.i().ok()).and_then(|p| u16::try_from(p).ok()).unwrap_or(0)
        }

        fn connect(&self, connect_id: i64, addr: &BleAddr, psm: u16) {
            let Ok(mut env) = self.vm.attach_current_thread_as_daemon() else { return };
            // This thread stays attached and never pops a native frame, so the
            // String's local ref would leak on every dial without its own frame.
            let res = env.with_local_frame(4, |env| -> jni::errors::Result<()> {
                let mac = env.new_string(mac_of(addr))?;
                let args = [JValue::Long(connect_id), JValue::Object(&mac), JValue::Int(i32::from(psm))];
                env.call_method(self.obj.as_obj(), "connect", "(JLjava/lang/String;I)V", &args)?;
                Ok(())
            });
            if res.is_err() {
                let _ = env.exception_clear();
            }
        }

        fn start_advertising(&self, psm: u16) {
            self.call_void("startAdvertising", "(I)V", &[JValue::Int(i32::from(psm))]);
        }

        fn stop_advertising(&self) {
            self.call_void("stopAdvertising", "()V", &[]);
        }

        fn start_scanning(&self) {
            self.call_void("startScanning", "()V", &[]);
        }

        fn stop_scanning(&self) {
            self.call_void("stopScanning", "()V", &[]);
        }

        fn close_channel(&self, ch_id: i64) {
            self.call_void("closeChannel", "(J)V", &[JValue::Long(ch_id)]);
        }
    }

    /// The radio as one bridge sees it: ids going out to the app carry that
    /// bridge's generation ([`super::tag`]).
    struct GenRadio {
        generation: u32,
        radio: Arc<JniRadio>,
    }

    impl BleRadio for GenRadio {
        fn listen(&self) -> u16 {
            self.radio.listen()
        }

        fn connect(&self, connect_id: i64, addr: &BleAddr, psm: u16) {
            match super::tag(self.generation, connect_id) {
                0 => tracing::warn!("ble radio: dial id out of range"),
                id => self.radio.connect(id, addr, psm),
            }
        }

        fn start_advertising(&self, psm: u16) {
            self.radio.start_advertising(psm);
        }

        fn stop_advertising(&self) {
            self.radio.stop_advertising();
        }

        fn start_scanning(&self) {
            self.radio.start_scanning();
        }

        fn stop_scanning(&self) {
            self.radio.stop_scanning();
        }

        fn close_channel(&self, ch_id: i64) {
            let id = super::tag(self.generation, ch_id);
            if id != 0 {
                self.radio.close_channel(id);
            }
        }
    }

    fn mac_of(addr: &BleAddr) -> String {
        let d = addr.device;
        format!("{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}", d[0], d[1], d[2], d[3], d[4], d[5])
    }

    fn addr_of(mac: &str) -> Option<BleAddr> {
        BleAddr::parse(&format!("ble0/{mac}")).ok()
    }

    struct State {
        slot: Option<Arc<BleRadioSlot>>,
        radio: Option<Arc<JniRadio>>,
        bridge: Option<Arc<BleRadioBridge>>,
        /// The current bridge's generation; bumped for every new bridge.
        generation: u32,
    }

    static STATE: Mutex<State> = Mutex::new(State { slot: None, radio: None, bridge: None, generation: 0 });

    fn state() -> std::sync::MutexGuard<'static, State> {
        STATE.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// A fresh bridge over the radio in the slot (a new engine, or a new radio).
    fn reinstall(st: &mut State) {
        match (&st.slot, &st.radio) {
            (Some(slot), Some(radio)) => {
                st.generation = super::next_gen(st.generation);
                let bridge = BleRadioBridge::new(Arc::new(GenRadio { generation: st.generation, radio: radio.clone() }));
                slot.install(bridge.clone());
                st.bridge = Some(bridge);
            }
            (Some(slot), None) => {
                slot.clear();
                st.bridge = None;
            }
            _ => st.bridge = None,
        }
    }

    /// The node's radio slot, armed before `start` (`node.rs`). A radio the
    /// app already installed goes into the new engine's slot at once. None
    /// (BLE off for this engine) drops any older slot and bridge.
    pub(crate) fn arm(slot: Option<Arc<BleRadioSlot>>) {
        let mut st = state();
        if let Some(old) = st.slot.take() {
            old.clear();
        }
        st.slot = slot;
        reinstall(&mut st);
    }

    /// Drop `slot`'s bridge once its engine has stopped. A newer engine's slot
    /// (armed while this one was stopping) is left alone.
    pub(crate) fn disarm(slot: &Arc<BleRadioSlot>) {
        let mut st = state();
        if st.slot.as_ref().is_some_and(|s| Arc::ptr_eq(s, slot)) {
            slot.clear();
            st.slot = None;
            st.bridge = None;
        }
    }

    /// The current bridge and its generation.
    fn bridge() -> Option<(u32, Arc<BleRadioBridge>)> {
        let st = state();
        st.bridge.clone().map(|b| (st.generation, b))
    }

    /// The bridge an app-held id belongs to, with the bridge's own id; none
    /// when it is from an older engine.
    fn bridge_for(tagged: i64) -> Option<(Arc<BleRadioBridge>, i64)> {
        let (generation, id) = super::untag(tagged);
        let st = state();
        match &st.bridge {
            Some(b) if generation == st.generation && id > 0 => Some((b.clone(), id)),
            _ => None,
        }
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeSetWanted(_env: JNIEnv, _c: JClass, on: jboolean) {
        super::set_wanted(on != JNI_FALSE);
    }

    /// Install the app's radio object (a `BleRadioJni`), or remove it with null.
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeInstall(env: JNIEnv, _c: JClass, radio: JObject) {
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let mut st = state();
            st.radio = if radio.is_null() {
                None
            } else {
                match (env.get_java_vm(), env.new_global_ref(&radio)) {
                    (Ok(vm), Ok(obj)) => Some(Arc::new(JniRadio { vm, obj })),
                    _ => None,
                }
            };
            reinstall(&mut st);
        }));
    }

    fn mac(env: &mut JNIEnv, s: &JString) -> Option<BleAddr> {
        env.get_string(s).ok().map(String::from).as_deref().and_then(addr_of)
    }

    fn mtu(v: jint) -> u16 {
        u16::try_from(v.clamp(23, 65535)).unwrap_or(23)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeInbound(
        mut env: JNIEnv, _c: JClass, mac_s: JString, send_mtu: jint, recv_mtu: jint,
    ) -> jlong {
        let (Some((generation, b)), Some(a)) = (bridge(), mac(&mut env, &mac_s)) else { return 0 };
        let ch = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| b.deliver_inbound(a, mtu(send_mtu), mtu(recv_mtu)))).unwrap_or(0);
        tagged_or_close(&b, generation, ch)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeConnectResult(
        mut env: JNIEnv, _c: JClass, connect_id: jlong, ok: jboolean, mac_s: JString, send_mtu: jint, recv_mtu: jint,
    ) -> jlong {
        // A dial from an older engine finds no bridge: 0, and the app closes the socket.
        let (Some((b, id)), Some(a)) = (bridge_for(connect_id), mac(&mut env, &mac_s)) else { return 0 };
        let (generation, _) = super::untag(connect_id);
        let ch = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            b.deliver_connect_result(id, ok != JNI_FALSE, a, mtu(send_mtu), mtu(recv_mtu))
        }))
        .unwrap_or(0);
        tagged_or_close(&b, generation, ch)
    }

    /// The app's id for a new channel, or 0 (and the channel dropped) if the
    /// bridge's id can't carry a generation.
    fn tagged_or_close(b: &BleRadioBridge, generation: u32, ch: i64) -> jlong {
        match super::tag(generation, ch) {
            0 if ch != 0 => {
                b.channel_closed(ch);
                0
            }
            id => id,
        }
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeScan(
        mut env: JNIEnv, _c: JClass, mac_s: JString, psm: jint, rssi: jint,
    ) {
        let (Some((_, b)), Some(a)) = (bridge(), mac(&mut env, &mac_s)) else { return };
        let psm = u16::try_from(psm).unwrap_or(0);
        let rssi = if rssi == i32::MIN { None } else { i16::try_from(rssi).ok() };
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| b.deliver_scan(a, psm, rssi)));
    }

    /// Bytes read from channel `ch_id` on the app's reader thread; waits for
    /// room rather than dropping (a hole would break the framing). False: stop.
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeRecv(
        env: JNIEnv, _c: JClass, ch_id: jlong, data: JByteArray, len: jint,
    ) -> jboolean {
        let Some((b, ch_id)) = bridge_for(ch_id) else { return JNI_FALSE };
        // Only the `len` bytes read, not the app's whole buffer (capped at its size,
        // so an out-of-range len can't leave a pending Java exception).
        let Ok(cap) = env.get_array_length(&data) else { return JNI_FALSE };
        let len = usize::try_from(len.clamp(0, cap)).unwrap_or(0);
        let mut buf = vec![0i8; len];
        if env.get_byte_array_region(&data, 0, &mut buf).is_err() {
            return JNI_FALSE;
        }
        let bytes: Vec<u8> = buf.into_iter().map(|b| b as u8).collect();
        let ok = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| b.deliver_recv_blocking(ch_id, &bytes))).unwrap_or(false);
        if ok { JNI_TRUE } else { JNI_FALSE }
    }

    /// The next outbound packet for `ch_id`, waiting up to `timeout_ms`; null
    /// when none came (check [`nativeChannelOpen`] to tell idle from closed).
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeNextSend(
        env: JNIEnv, _c: JClass, ch_id: jlong, timeout_ms: jint,
    ) -> jbyteArray {
        let Some((b, ch_id)) = bridge_for(ch_id) else { return std::ptr::null_mut() };
        let wait = Duration::from_millis(u64::try_from(timeout_ms.max(0)).unwrap_or(0));
        match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| b.next_send(ch_id, wait))).ok().flatten() {
            Some(bytes) => env.byte_array_from_slice(&bytes).map(|a| a.into_raw()).unwrap_or(std::ptr::null_mut()),
            None => std::ptr::null_mut(),
        }
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeChannelOpen(_env: JNIEnv, _c: JClass, ch_id: jlong) -> jboolean {
        match bridge_for(ch_id) {
            Some((b, id)) if b.channel_open(id) => JNI_TRUE,
            _ => JNI_FALSE,
        }
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_nearby_BleBridge_nativeChannelClosed(_env: JNIEnv, _c: JClass, ch_id: jlong) {
        if let Some((b, id)) = bridge_for(ch_id) {
            b.channel_closed(id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_carry_their_engine_generation() {
        assert_eq!(untag(tag(1, 1)), (1, 1));
        assert_eq!(untag(tag(7, 42)), (7, 42));
        assert_ne!(tag(1, 5), tag(2, 5), "same bridge id, other engine: other app id");
        assert!(tag(i32::MAX as u32, i64::from(u32::MAX)) > 0, "stays positive at the top generation");
        assert_eq!(tag(3, 0), 0, "0 stays the refused answer");
        assert_eq!(tag(3, -1), 0);
        assert_eq!(tag(3, i64::from(u32::MAX) + 1), 0, "too big to tag is refused, not wrapped");
        assert_eq!(untag(0).0, 0, "generation 0 is never a live bridge");
        assert_eq!(next_gen(0), 1);
        assert_eq!(next_gen(i32::MAX as u32), 1);
    }

    #[test]
    fn ble_is_in_the_config_only_when_wanted() {
        set_wanted(false);
        assert_eq!(yaml(), "");
        set_wanted(true);
        let block = yaml();
        set_wanted(false);
        let config: fips::Config = serde_yaml::from_str(&format!(
            "node:\n  control:\n    enabled: false\ntransports:\n  udp:\n    bind_addr: \"127.0.0.1:0\"\n{block}peers: []\n"
        ))
        .expect("parses");
        let ble: Vec<_> = config.transports.ble.iter().collect();
        assert_eq!(ble.len(), 1, "one ble instance");
        assert_eq!(ble[0].1.adapter(), "ble0");
        assert!(!block.contains("npub") && !block.contains("nsec"), "no key in the block");
    }
}
