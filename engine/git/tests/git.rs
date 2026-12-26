//! Compares with the real git on this machine where the output has a fixed format, and checks behaviour elsewhere.
use codexdev_git::{call, prepare, run_command, set_credentials, Credentials};
use serde_json::json;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Once;

fn setup(name: &str) -> PathBuf {
    static ONCE: Once = Once::new();
    let base = std::env::temp_dir().join(format!("codexdev-git-{}", std::process::id()));
    ONCE.call_once(|| {
        std::fs::create_dir_all(base.join("home")).unwrap();
        std::fs::write(base.join("home/.gitconfig"), "[user]\n\tname = Test\n\temail = test@example.com\n[init]\n\tdefaultBranch = main\n").unwrap();
        prepare(&base.join("home"));
    });
    let folder = base.join(name);
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::canonicalize(folder).unwrap()
}
fn ours(folder: &Path, args: &str) -> (i32, String, String) {
    let (mut out, mut err) = (Vec::new(), Vec::new());
    let args: Vec<String> = args.split('|').map(String::from).collect();
    let status = run_command(folder, &args, &mut out, &mut err);
    (status, String::from_utf8(out).unwrap(), String::from_utf8(err).unwrap())
}
fn ok(folder: &Path, args: &str) -> String { let (s, o, e) = ours(folder, args); assert_eq!(s, 0, "{args}: {o}{e}"); o }
fn real(folder: &Path, args: &str) -> String {
    let home = folder.parent().unwrap().join("home");
    let o = Command::new("git").args(args.split('|')).current_dir(folder).env("HOME", home).env("GIT_CONFIG_NOSYSTEM", "1").env("TZ", "UTC").output().unwrap();
    // Git ends such header lines with a tab when a name has a space; libgit2 does not.
    String::from_utf8(o.stdout).unwrap().replace("txt\t\n", "txt\n").replace("+00:00", "Z") // older versions of Git
}
fn same(folder: &Path, args: &str) { assert_eq!(ok(folder, args), real(folder, args), "git {args}"); }
fn write(folder: &Path, name: &str, text: &str) { let p = folder.join(name); std::fs::create_dir_all(p.parent().unwrap()).unwrap(); std::fs::write(p, text).unwrap(); }

#[test]
fn everyday_work_matches_git() {
    let f = setup("everyday");
    ok(&f, "init");
    same(&f, "status|--porcelain|-b");
    write(&f, "a.txt", "eins\nzwei\ndrei\n");
    write(&f, "ordner/z b.txt", "x\n");
    write(&f, ".gitignore", "*.log\n");
    write(&f, "x.log", "nein\n");
    ok(&f, "config|core.quotepath|false");
    same(&f, "status|--porcelain|--untracked-files=all");
    same(&f, "status|--porcelain|a.txt");
    same(&f, "status|--porcelain|--|ordner");
    same(&f, "status|--porcelain|ordner/z b.txt");
    same(&f, "status|--short|.");
    ok(&f, "add|.");
    same(&f, "ls-files");
    same(&f, "diff|--cached|--stat");
    let (status, out, _) = ours(&f, "commit|-m|Erster Commit|-m|Mit Text");
    assert!(status == 0 && out.contains("(root-commit)"), "{out}");
    same(&f, "log");
    same(&f, "log|--oneline|-1");
    same(&f, "log|--format=%H%x09%an <%ae>%n%s;%b;%aI;%ad");
    same(&f, "show|HEAD|--stat|--format=%h");
    same(&f, "show|HEAD:a.txt");
    write(&f, "a.txt", "eins\nZWEI\ndrei\nvier");
    std::fs::rename(f.join("ordner/z b.txt"), f.join("neu.txt")).unwrap();
    same(&f, "diff");
    same(&f, "diff|--name-status");
    same(&f, "diff|HEAD|--|a.txt");
    same(&f, "diff|-U0|a.txt");
    ok(&f, "add|-A");
    same(&f, "status|--porcelain");
    same(&f, "status|-s|-b");
    same(&f, "diff|--cached");
    same(&f, "diff|--cached|--stat");
    ok(&f, "commit|-am|Zweiter");
    same(&f, "log|--stat|--format=%s");
    same(&f, "log|--oneline|--|a.txt");
    same(&f, "diff|HEAD~1..HEAD|--name-only");
    for a in ["rev-parse|HEAD", "rev-parse|--short|HEAD~1", "rev-parse|--abbrev-ref|HEAD", "rev-parse|--show-toplevel", "rev-parse|--git-dir", "rev-parse|--is-inside-work-tree", "branch|--show-current", "branch"] { same(&f, a); }
    let inside = f.join("ordner"); std::fs::create_dir_all(&inside).unwrap();
    same(&inside, "rev-parse|--show-prefix");
    assert_eq!(real(&f, "fsck|--strict"), "");
}

#[test]
fn branches_merges_and_undoing() {
    let f = setup("branches");
    ok(&f, "init|-b|haupt");
    write(&f, "a.txt", "1\n2\n3\n4\n5\n");
    ok(&f, "add|a.txt"); ok(&f, "commit|-qm|eins");
    ok(&f, "checkout|-b|neu");
    write(&f, "a.txt", "1\n2\n3\n4\nfünf\n");
    ok(&f, "commit|-am|neu");
    ok(&f, "switch|haupt");
    assert_eq!(std::fs::read_to_string(f.join("a.txt")).unwrap(), "1\n2\n3\n4\n5\n");
    write(&f, "a.txt", "eins\n2\n3\n4\n5\n");
    let (s, _, e) = ours(&f, "checkout|neu");
    assert!(s != 0 && !e.is_empty(), "local changes must block a checkout");
    assert_eq!(std::fs::read_to_string(f.join("a.txt")).unwrap(), "eins\n2\n3\n4\n5\n");
    ok(&f, "commit|-am|haupt");
    ok(&f, "merge|neu");
    assert_eq!(std::fs::read_to_string(f.join("a.txt")).unwrap(), "eins\n2\n3\n4\nfünf\n");
    same(&f, "log|--oneline|-1");
    ok(&f, "checkout|-b|streit|HEAD~2");
    write(&f, "a.txt", "ONE\n2\n3\n4\n5\n"); ok(&f, "commit|-am|streit");
    ok(&f, "checkout|haupt");
    let (s, o, _) = ours(&f, "merge|streit");
    assert!(s == 1 && o.contains("CONFLICT"), "{o}");
    assert!(ours(&f, "commit|-m|trotzdem").0 != 0, "a conflict cannot be committed");
    write(&f, "a.txt", "gelöst\n"); ok(&f, "add|a.txt"); ok(&f, "commit|-m|gelöst");
    assert_eq!(real(&f, "log|-1|--format=%p").split_whitespace().count(), 2);
    let (s, _, _) = ours(&f, "branch|-d|neu"); assert_eq!(s, 0);

    write(&f, "a.txt", "weg\n"); write(&f, "b.txt", "neu\n");
    ok(&f, "add|."); same(&f, "status|--porcelain");
    ok(&f, "restore|--staged|a.txt"); same(&f, "status|--porcelain");
    ok(&f, "checkout|--|a.txt"); same(&f, "status|--porcelain");
    ok(&f, "reset"); same(&f, "status|--porcelain");
    ok(&f, "stash|push|-u"); same(&f, "status|--porcelain"); assert!(!f.join("b.txt").exists());
    ok(&f, "stash|pop"); assert!(f.join("b.txt").exists());
    ok(&f, "add|b.txt"); ok(&f, "commit|-m|b"); ok(&f, "mv|b.txt|c.txt"); same(&f, "status|--porcelain");
    ok(&f, "commit|-m|c"); ok(&f, "rm|c.txt"); same(&f, "status|--porcelain"); assert!(!f.join("c.txt").exists());
    ok(&f, "reset|--hard|HEAD~1"); assert!(f.join("b.txt").exists());
    ok(&f, "tag|v1"); same(&f, "tag"); same(&f, "log|--oneline|--decorate|-1");
}

#[test]
fn servers() {
    let base = setup("server");
    ok(&base, "init"); // the parent folder of a bare server does not matter
    Command::new("git").args(["init", "-q", "--bare", "-b", "main", "s.git"]).current_dir(&base).status().unwrap();
    let url = format!("file://{}/s.git", base.display());
    let a = base.join("a"); std::fs::create_dir_all(&a).unwrap();
    ok(&a, "init"); write(&a, "x", "1\n"); ok(&a, "add|x"); ok(&a, "commit|-m|1");
    ok(&a, &format!("remote|add|origin|{url}"));
    ok(&a, "push|-u|origin|main"); same(&a, "status|-sb");
    ok(&base, &format!("clone|{url}|b"));
    let b = base.join("b");
    write(&b, "y", "2\n"); ok(&b, "add|y"); ok(&b, "commit|-m|2"); same(&b, "status|-sb"); ok(&b, "push");
    ok(&a, "pull"); assert!(a.join("y").exists());
    write(&b, "x", "b\n"); ok(&b, "commit|-am|b"); ok(&b, "push");
    write(&a, "z", "a\n"); ok(&a, "add|z"); ok(&a, "commit|-m|a");
    let (s, _, e) = ours(&a, "push"); assert!(s != 0 && !e.is_empty(), "behind the server");
    assert_eq!(call(&a, &json!({"op": "pull"})).unwrap(), json!("merged"));
    call(&a, &json!({"op": "push"})).unwrap();
    let st = call(&a, &json!({"op": "status"})).unwrap();
    assert_eq!((st["ahead"].as_u64(), st["behind"].as_u64()), (Some(0), Some(0)), "{st}");
}

#[test]
fn the_apps_git_view() {
    let f = setup("view");
    call(&f, &json!({"op": "init"})).unwrap();
    write(&f, "a[1].txt", "1\n"); write(&f, "b.txt", "2\n"); write(&f, "neu/c.txt", "3\n");
    let st = call(&f, &json!({"op": "status"})).unwrap();
    assert_eq!(st["files"].as_array().unwrap().len(), 3, "{st}");
    assert!(st["empty"].as_bool().unwrap());
    call(&f, &json!({"op": "stage", "paths": ["a[1].txt"]})).unwrap();
    let st = call(&f, &json!({"op": "status"})).unwrap();
    assert_eq!(st["files"][0]["staged"], "A", "{st}");
    call(&f, &json!({"op": "unstage", "paths": ["a[1].txt"]})).unwrap();
    call(&f, &json!({"op": "stage"})).unwrap();
    call(&f, &json!({"op": "commit", "message": "Alles"})).unwrap();
    assert!(call(&f, &json!({"op": "commit", "message": "Nichts"})).is_err());
    write(&f, "a[1].txt", "anders\n"); write(&f, "b.txt", "bleibt\n"); write(&f, "neu/d.txt", "neu\n");
    let d = call(&f, &json!({"op": "diff", "paths": ["neu/d.txt"]})).unwrap();
    assert!(d.as_str().unwrap().contains("+neu"), "{d}");
    // Only the chosen files, and names with special characters are names, not patterns.
    call(&f, &json!({"op": "discard", "paths": ["a[1].txt", "neu/d.txt"]})).unwrap();
    assert_eq!(std::fs::read_to_string(f.join("a[1].txt")).unwrap(), "1\n");
    assert_eq!(std::fs::read_to_string(f.join("b.txt")).unwrap(), "bleibt\n");
    assert!(!f.join("neu/d.txt").exists());
    assert!(call(&f, &json!({"op": "discard", "paths": ["../../x"]})).is_err());
    assert!(call(&f, &json!({"op": "discard", "paths": []})).is_err());
    call(&f, &json!({"op": "checkout", "name": "idee", "create": true})).unwrap();
    assert_eq!(call(&f, &json!({"op": "branches"})).unwrap().as_array().unwrap().len(), 2);
    assert_eq!(call(&f, &json!({"op": "log"})).unwrap()[0]["summary"], "Alles");
}

#[test]
fn refuses_what_it_cannot_do() {
    let f = setup("refuse");
    ok(&f, "init");
    for a in ["bisect|start", "commit|--fixup|x", "rebase|main", "diff|--word-diff", "log|--since=1", "push|--mirror"] {
        let (s, _, e) = ours(&f, a);
        assert!(s != 0 && e.contains("not supported"), "{a}: {s} {e}");
    }
    let none = setup("home");
    assert!(ours(&none, "status").0 == 128);
    set_credentials(vec![Credentials { host: "github.com".into(), user: "u".into(), token: "geheim".into(), commands: false }]);
    let out = ok(&f, "config|--list");
    assert!(!out.contains("geheim"));
}

/// Over HTTP against the real server side of git, with sign-in. Then a public repository on github.com, if there is a network.
#[test]
fn over_http() {
    let base = setup("http");
    let server = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/git_http_server.py");
    Command::new("git").args(["init", "-q", "--bare", "-b", "main", "s.git"]).current_dir(&base).status().unwrap();
    Command::new("git").args(["-C", "s.git", "config", "http.receivepack", "true"]).current_dir(&base).status().unwrap();
    let mut child = Command::new("python3").arg(server).args(["--root", base.to_str().unwrap(), "--port", "18099"]).spawn().unwrap();
    std::thread::sleep(std::time::Duration::from_millis(700));
    let result = std::panic::catch_unwind(|| {
        let a = base.join("a"); std::fs::create_dir_all(&a).unwrap();
        ok(&a, "init"); write(&a, "x", &"zeile\n".repeat(50_000)); ok(&a, "add|x"); ok(&a, "commit|-m|1");
        ok(&a, "remote|add|origin|http://127.0.0.1:18099/alt/s.git"); // redirects to /s.git
        let sign_in = |token: &str, commands| set_credentials(vec![Credentials { host: "127.0.0.1:18099".into(), user: "".into(), token: token.into(), commands }]);
        assert!(ours(&a, "push").2.contains("no sign-in for"), "none stored");
        sign_in("geheim", false);
        assert!(ours(&a, "push").2.contains("has not allowed commands"));
        call(&a, &json!({"op": "push"})).unwrap();
        sign_in("falsch", true);
        write(&a, "y", "2\n"); ok(&a, "add|y"); ok(&a, "commit|-m|2");
        assert!(ours(&a, "push").2.contains("authentication failed"));
        sign_in("geheim", true);
        ok(&a, "push");
        ok(&base, "clone|http://127.0.0.1:18099/s.git|b");
        assert_eq!(std::fs::read_to_string(base.join("b/y")).unwrap(), "2\n");
        assert!(ours(&base, "clone|http://127.0.0.1:18099/fehlt.git").2.contains("not found"));
    });
    child.kill().unwrap();
    child.wait().unwrap();
    result.unwrap();
    if std::env::var_os("CODEXDEV_ONLINE").is_some() {
        ok(&base, "clone|https://github.com/octocat/Hello-World.git");
        assert!(base.join("Hello-World/README").exists());
    }
}
