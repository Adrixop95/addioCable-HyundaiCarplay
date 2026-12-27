//! Broadcom bcmdhd "Android private command" ioctl (SIOCDEVPRIVATE+1 on the interface) - the only
//! way to reach driver commands such as `COUNTRY DK` and LG's OEM `add_ie`/`del_ie` vendor IE
//! handler (`wl_android_add_vendor_ie` -> `wldev_iovar_setbuf("ie", ...)`) on this head unit.

use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};

const SIOCDEVPRIVATE_1: u64 = 0x89F1;
const MAX_CMD_LEN: usize = 1000;
const PRIV_BUF_LEN: usize = 1024;

/// bcmdhd's android_wifi_priv_cmd for a 64-bit caller.
#[repr(C)]
struct PrivCmd {
    buf: *mut u8,
    used_len: i32,
    total_len: i32,
}

/// struct ifreq: 16-byte name + 24-byte union (we use its first member, ifr_data).
#[repr(C)]
struct IfReq {
    name: [u8; 16],
    data: *mut PrivCmd,
    _pad: [u8; 16],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BatchItem {
    pub cmd: String,
    pub optional: bool,
    pub result: Result<(i32, String), String>,
}

/// Parse one `--batch` argument: a leading `?` marks an optional cleanup command (such as
/// `?del_ie 0 00a040 ...`, which returns `-EINVAL` in `bcmdhd.ko` when the IE is not yet present).
pub fn parse_batch_cmd(raw: &str) -> (bool, &str) {
    match raw.strip_prefix('?') {
        Some(rest) => (true, rest),
        None => (false, raw),
    }
}

/// Redact raw vendor IE payload hex (which may embed BT/Wi-Fi MAC sub-TLVs) before printing to logs.
pub fn redact_cmd_for_log(cmd: &str) -> String {
    let mut parts = cmd.split_whitespace();
    let (Some(verb), Some(flag), Some(oui), Some(hex), None) =
        (parts.next(), parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return cmd.to_string();
    };
    if verb.eq_ignore_ascii_case("add_ie") || verb.eq_ignore_ascii_case("del_ie") {
        format!("{verb} {flag} {oui} <{}B>", hex.len() / 2)
    } else {
        cmd.to_string()
    }
}

/// Exit code for a `--batch` run: `0` when every required (non-optional) command succeeded.
pub fn batch_exit_code(items: &[BatchItem]) -> i32 {
    if items.iter().all(|it| it.optional || matches!(it.result, Ok((rc, _)) if rc >= 0)) {
        0
    } else {
        1
    }
}

fn open_ioctl_sock() -> Result<OwnedFd, String> {
    let fd = unsafe { libc::socket(libc::AF_INET, libc::SOCK_DGRAM, 0) };
    if fd < 0 {
        return Err(format!("socket: {}", std::io::Error::last_os_error()));
    }
    Ok(unsafe { OwnedFd::from_raw_fd(fd) })
}

fn run_on_fd(fd: RawFd, iface: &str, cmd: &str) -> Result<(i32, String), String> {
    if iface.len() >= 16 || cmd.len() >= MAX_CMD_LEN {
        return Err("interface name or command too long".into());
    }
    let mut buf = vec![0u8; PRIV_BUF_LEN];
    buf[..cmd.len()].copy_from_slice(cmd.as_bytes());
    let mut pc = PrivCmd {
        buf: buf.as_mut_ptr(),
        used_len: cmd.len() as i32 + 1,
        total_len: buf.len() as i32,
    };
    let mut ifr = IfReq { name: [0; 16], data: &mut pc, _pad: [0; 16] };
    ifr.name[..iface.len()].copy_from_slice(iface.as_bytes());
    let rc = unsafe { libc::ioctl(fd, SIOCDEVPRIVATE_1 as _, &mut ifr as *mut IfReq) };
    if rc < 0 {
        return Err(format!("ioctl: {}", std::io::Error::last_os_error()));
    }
    let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
    Ok((rc, String::from_utf8_lossy(&buf[..end]).trim().to_string()))
}

/// Run one private command; Ok((ioctl result, reply text)).
pub fn run(iface: &str, cmd: &str) -> Result<(i32, String), String> {
    if iface.len() >= 16 || cmd.len() >= MAX_CMD_LEN {
        return Err("interface name or command too long".into());
    }
    let sock = open_ioctl_sock()?;
    run_on_fd(sock.as_raw_fd(), iface, cmd)
}

/// Execute multiple private commands on a single `AF_INET` socket (one process fork on cold boot).
pub fn run_batch(iface: &str, raw_cmds: &[&str]) -> Result<Vec<BatchItem>, String> {
    if iface.len() >= 16 {
        return Err("interface name too long".into());
    }
    let sock = open_ioctl_sock()?;
    let mut out = Vec::with_capacity(raw_cmds.len());
    for &raw in raw_cmds {
        let (optional, cmd) = parse_batch_cmd(raw);
        let result = run_on_fd(sock.as_raw_fd(), iface, cmd);
        out.push(BatchItem { cmd: cmd.to_string(), optional, result });
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn batch_cmd_parsing_exit_code_and_redaction() {
        assert_eq!(parse_batch_cmd("?del_ie 0 00a040 00020021"), (true, "del_ie 0 00a040 00020021"));
        assert_eq!(parse_batch_cmd("add_ie 0 00a040 00020021"), (false, "add_ie 0 00a040 00020021"));

        // Optional cleanup failures (e.g. del_ie -EINVAL when IE not present yet) do not fail batch
        let ok_items = vec![
            BatchItem {
                cmd: "del_ie 0 00a040 00020021".into(),
                optional: true,
                result: Err("ioctl: Invalid argument (os error 22)".into()),
            },
            BatchItem {
                cmd: "add_ie 0 00a040 00020021".into(),
                optional: false,
                result: Ok((0, "OK".into())),
            },
        ];
        assert_eq!(batch_exit_code(&ok_items), 0);

        // Required command failure fails the batch
        let fail_items = vec![
            ok_items[0].clone(),
            BatchItem {
                cmd: "add_ie 2 00a040 00020021".into(),
                optional: false,
                result: Err("ioctl: Invalid argument (os error 22)".into()),
            },
        ];
        assert_eq!(batch_exit_code(&fail_items), 1);

        // Vendor IE payload hex (which embeds BT/Wi-Fi MACs) is redacted in log output
        let red = redact_cmd_for_log("add_ie 0 00a040 000200210606aabbcc123456");
        assert_eq!(red, "add_ie 0 00a040 <12B>");
        assert!(!red.contains("aabbcc123456"));
        assert_eq!(redact_cmd_for_log("COUNTRY DK"), "COUNTRY DK");
    }

    #[test]
    fn run_batch_rejects_oversized_iface_and_accepts_large_vendor_ie() {
        assert!(run_batch("waytoolonginterfacename", &["COUNTRY DK"]).is_err());
        // 252-byte vendor IE payload (504 hex chars) + "add_ie 0 00a040 " (16) = 520 < MAX_CMD_LEN
        let payload = format!("add_ie 0 00a040 {}", "aa".repeat(252));
        assert!(payload.len() < MAX_CMD_LEN);
        assert_eq!(redact_cmd_for_log(&payload), "add_ie 0 00a040 <252B>");
    }
}
