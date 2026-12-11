use super::super::pty::*;
use super::*;

fn mint_terminal() -> u64 {
    let slot = roc_pty_mint();
    // SAFETY: The hosted function gave the test a live Roc box.
    unsafe { *slot.cast::<u64>() }
}

fn launch_console(request: &Request) -> u64 {
    GRANTED.set(true);
    let token = mint_terminal();
    assert_eq!(Token(token).kind(), host_handles::token::Kind(85));
    let answer = take(roc_pty_spawn(
        token,
        list(&request::encode(request)),
        80,
        24,
    ));
    assert!(answer.is_empty(), "launch failed: {answer:?}");
    token
}

fn drain(token: u64) -> String {
    let mut text = Vec::new();
    loop {
        match take(roc_pty_read(token)).as_slice() {
            [0, bytes @ ..] => text.extend(bytes),
            [1] => return String::from_utf8(text).unwrap(),
            other => panic!("console read failed: {other:?}"),
        }
    }
}

#[test]
fn cmd_grant_alone_denies_console_launch() {
    Jobs::new(1).run(true, || {
        GRANTED.set(false);
        let token = mint_terminal();
        let command = request::encode(&command("cmd.exe", &[]));
        assert_eq!(
            take(roc_pty_spawn(token, list(&command), 120, 30)),
            [NOT_GRANTED]
        );
    });
}

#[test]
fn simulated_console_handles_input_resize_and_eof() {
    let io = Arc::new(Mutex::new(crate::spec::io::SpecIo::default()));
    Jobs::new(1).run_simulated(false, &io, || {
        let token = launch_console(&command("missing.exe", &[]));
        let control = mint_terminal();
        assert!(take(roc_pty_writer(token, control)).is_empty());
        assert_eq!(take(roc_pty_write(token, list(b"x"))), [CLOSED]);
        assert_eq!(take(roc_pty_read(control)), [CLOSED]);
        assert_eq!(take(roc_pty_resize(control, 0, 32)), [122]);
        assert_eq!(take(roc_pty_resize(control, 32, 32768)), [122]);
        assert!(take(roc_pty_resize(control, 100, 32)).is_empty());
        assert!(take(roc_pty_write(control, list(b"echo hello\rexit\r"))).is_empty());
        let text = drain(token);
        assert!(text.contains("\r\n100x32\r\n"));
        assert!(text.contains("\r\nhello\r\n"));
        assert_eq!(take(roc_pty_wait(token)), [0, 0, 0, 0, 0]);
    });
}

#[test]
fn cmd_interacts_over_conpty_and_returns_exit_code() {
    Jobs::new(1).run(false, || {
        let mut command = command("cmd.exe", &["/d", "/q"]);
        command
            .env
            .push(("PTY_TEST".into(), "interactive-verified".into()));
        let token = launch_console(&command);
        let control = mint_terminal();
        assert!(take(roc_pty_writer(token, control)).is_empty());
        assert!(take(roc_pty_resize(control, 100, 32)).is_empty());
        assert!(take(roc_pty_write(control, list(b"echo %PTY_TEST%\rexit 23\r"))).is_empty());
        let text = drain(token);
        assert!(
            text.contains("interactive-verified"),
            "unexpected transcript: {text:?}"
        );
        assert_eq!(take(roc_pty_wait(token)), [0, 23, 0, 0, 0]);
    });
}

#[test]
fn killing_the_console_is_idempotent() {
    Jobs::new(1).run(false, || {
        let token = launch_console(&command("cmd.exe", &["/d"]));
        assert!(take(roc_pty_kill(token)).is_empty());
        assert!(take(roc_pty_kill(token)).is_empty());
        assert_eq!(take(roc_pty_wait(token)), [0, 1, 0, 0, 0]);
        let _ = drain(token);
    });
}
