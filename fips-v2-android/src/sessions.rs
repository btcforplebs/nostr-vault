//! End-to-end sessions, read for status. `peers` lists only direct links; a
//! device can still be reached through another node (a public seed both link
//! to) when the direct UDP punch fails. The app shows such a device as
//! reached "through a public seed" instead of Offline.

use anyhow::Result;

/// Npubs with an established session, in order, without repeats. The fork's
/// embedded `sessions` command answers what `show_sessions` gives.
pub(crate) fn mesh_sessions(control: &tokio::sync::mpsc::Sender<fips::control::ControlMessage>) -> Result<Vec<String>> {
    crate::control_request_within(control, "sessions", serde_json::json!({}), crate::STATUS_PEERS_TIMEOUT)
        .map(|d| established_npubs(d.as_ref()))
}

fn established_npubs(data: Option<&serde_json::Value>) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for row in data.and_then(|d| d["sessions"].as_array()).into_iter().flatten() {
        if row["state"].as_str() != Some("established") {
            continue;
        }
        if let Some(npub) = row["npub"].as_str().filter(|n| n.starts_with("npub1"))
            && !out.iter().any(|n| n == npub)
        {
            out.push(npub.to_string());
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_established_sessions_count() {
        let data = json!({"sessions": [
            {"npub": "npub1box", "state": "established"},
            {"npub": "npub1half", "state": "initiating"},
            {"npub": "npub1wait", "state": "awaiting_msg3"},
            {"npub": "npub1box", "state": "established"},
            {"npub": "nope", "state": "established"},
            {"state": "established"},
        ]});
        assert_eq!(established_npubs(Some(&data)), vec!["npub1box".to_string()]);
        assert!(established_npubs(None).is_empty());
        assert!(established_npubs(Some(&json!({}))).is_empty());
    }
}
