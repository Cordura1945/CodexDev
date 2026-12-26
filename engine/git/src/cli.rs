//! The `git` command: the part of Git that coding agents and people use day to day, with Git's own output formats.
//! What is missing says so and fails; it never pretends.
use crate::ops::{self, Result};
use git2::{BranchType, Diff, DiffFormat, DiffStatsFormat, ObjectType, Repository, ResetType};
use std::io::Write;
use std::path::{Component, Path, PathBuf};

const COMMANDS: &str = "add branch checkout clone commit config diff fetch init log ls-files merge mv pull push remote reset restore rev-parse rm show stash status switch tag";

pub fn run(folder: &Path, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> i32 {
    let mut folder = folder.to_path_buf();
    let mut rest = args;
    while let Some(first) = rest.first() {
        match first.as_str() {
            "-C" if rest.len() > 1 => { folder = clean(&folder.join(&rest[1])); rest = &rest[2..] }
            "-c" if rest.len() > 1 => rest = &rest[2..],
            "--no-pager" | "-P" | "--no-optional-locks" => rest = &rest[1..],
            _ => break,
        }
    }
    let Some(command) = rest.first() else { let _ = writeln!(err, "usage: git <command>\ncommands: {COMMANDS}"); return 1 };
    let mut git = Git { folder, out, options: Vec::new(), values: Vec::new(), paths: Vec::new() };
    match git.dispatch(command, &rest[1..]) {
        Ok(status) => status,
        Err(message) if message.is_empty() => 1,
        Err(message) => { let _ = writeln!(err, "fatal: {message}"); 128 }
    }
}

fn clean(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for c in path.components() { match c { Component::ParentDir => { out.pop(); } Component::CurDir => {} other => out.push(other) } }
    out
}

fn e(x: git2::Error) -> String { ops::text(x) }

struct Git<'a> { folder: PathBuf, out: &'a mut dyn Write, options: Vec<String>, values: Vec<String>, paths: Vec<String> }

macro_rules! say { ($g:expr, $($a:tt)*) => { writeln!($g.out, $($a)*).map_err(|_| String::new())? } }

impl Git<'_> {
    /// Splits into options, values and paths after `--`. `with_value` lists the options that take one.
    fn split(&mut self, args: &[String], with_value: &[&str], known: &[&str]) -> Result<()> {
        let mut i = 0;
        while i < args.len() {
            let a = &args[i];
            if a == "--" { self.paths = args[i + 1..].to_vec(); break }
            if a.starts_with('-') && a.len() > 1 {
                let name = a.split('=').next().unwrap_or(a);
                if with_value.contains(&name) {
                    let value = if let Some((_, v)) = a.split_once('=') { v.to_string() } else { i += 1; args.get(i).cloned().ok_or(format!("option {a} needs a value"))? };
                    self.options.push(format!("{name}={value}"));
                } else if known.contains(&name) { self.options.push(a.clone()) }
                else if !a.starts_with("--") && a.len() > 2 && with_value.contains(&&a[..2]) { self.options.push(format!("{}={}", &a[..2], &a[2..])) }
                else if !a.starts_with("--") && a.len() > 2 && a[1..].chars().all(|c| known.contains(&format!("-{c}").as_str()) || with_value.contains(&format!("-{c}").as_str())) {
                    // Combined, such as -am "text"
                    for c in a[1..].chars() {
                        let one = format!("-{c}");
                        if with_value.contains(&one.as_str()) { i += 1; self.options.push(format!("{one}={}", args.get(i).cloned().ok_or(format!("option {one} needs a value"))?)) } else { self.options.push(one) }
                    }
                } else { return Err(format!("option {a} is not supported by the git in CodexDEV")) }
            } else { self.values.push(a.clone()) }
            i += 1;
        }
        Ok(())
    }
    fn has(&self, names: &[&str]) -> bool { self.options.iter().any(|o| names.contains(&o.split('=').next().unwrap_or(o))) }
    fn value(&self, names: &[&str]) -> Option<String> { self.options.iter().rev().find_map(|o| o.split_once('=').filter(|(n, _)| names.contains(n)).map(|(_, v)| v.to_string())) }
    fn repo(&self) -> Result<Repository> { Repository::discover(&self.folder).map_err(|_| "not a git repository (or any of the parent directories): .git".into()) }
    fn root(&self, repo: &Repository) -> Result<PathBuf> { repo.workdir().map(|p| std::fs::canonicalize(p).unwrap_or(p.to_path_buf())).ok_or("this operation must be run in a work tree".into()) }

    /// A path as typed, seen from the repository's root. "." at the root becomes "".
    fn relative(&self, repo: &Repository, path: &str) -> Result<String> {
        let here = std::fs::canonicalize(&self.folder).unwrap_or(self.folder.clone());
        let full = clean(&here.join(path));
        // Links in the path itself, such as /var for /private/var, but not the last part: it may be a tracked link.
        let full = match (full.parent().and_then(|p| std::fs::canonicalize(p).ok()), full.file_name()) { (Some(p), Some(n)) => p.join(n), _ => full };
        full.strip_prefix(self.root(repo)?).map(|p| p.to_string_lossy().into_owned()).map_err(|_| format!("{path}: '{path}' is outside repository"))
    }
    fn relatives(&self, repo: &Repository, paths: &[String]) -> Result<Vec<String>> { paths.iter().map(|p| self.relative(repo, p)).collect() }

    /// Values are revisions first and paths after them, as Git reads them without "--".
    fn revisions(&mut self, repo: &Repository) -> Result<Vec<String>> {
        if !self.paths.is_empty() { return Ok(std::mem::take(&mut self.values)) }
        let mut revisions = Vec::new();
        for v in std::mem::take(&mut self.values) {
            let is_revision = self.paths.is_empty() && v.split("..").filter(|s| !s.is_empty()).all(|s| repo.revparse_single(s.trim_start_matches('.')).is_ok());
            if is_revision { revisions.push(v) }
            else if self.folder.join(&v).symlink_metadata().is_ok() || repo.index().ok().and_then(|i| self.relative(repo, &v).ok().map(|p| tracked(&i, &p))).unwrap_or(false) { self.paths.push(v) }
            else { return Err(format!("ambiguous argument '{v}': unknown revision or path not in the working tree.")) }
        }
        Ok(revisions)
    }

    fn dispatch(&mut self, command: &str, args: &[String]) -> Result<i32> {
        match command {
            "--version" | "version" => { let v = git2::Version::get().libgit2_version(); say!(self, "git version 2.0.0 (CodexDEV, libgit2 {}.{}.{})", v.0, v.1, v.2); Ok(0) }
            "help" | "--help" => { say!(self, "The git in CodexDEV supports: {COMMANDS}"); Ok(0) }
            "init" => {
                self.split(args, &["-b", "--initial-branch"], &["-q", "--quiet"])?;
                let folder = self.values.first().map(|v| self.folder.join(v)).unwrap_or(self.folder.clone());
                let new = Repository::open(&folder).is_err();
                let repo = ops::init(&folder)?;
                if let (Some(b), true) = (self.value(&["-b", "--initial-branch"]), new) { repo.set_head(&format!("refs/heads/{b}")).map_err(e)? }
                if !self.has(&["-q", "--quiet"]) { say!(self, "{} Git repository in {}", if new { "Initialized empty" } else { "Reinitialized existing" }, repo.path().display()) }
                Ok(0)
            }
            "clone" => {
                self.split(args, &["-b", "--branch", "--depth"], &["-q", "--quiet", "--single-branch"])?;
                let url = self.values.first().ok_or("You must specify a repository to clone.")?.clone();
                let name = self.values.get(1).cloned().unwrap_or_else(|| url.trim_end_matches('/').rsplit('/').next().unwrap_or("repo").trim_end_matches(".git").into());
                let target = self.folder.join(&name);
                if target.read_dir().map(|mut d| d.next().is_some()).unwrap_or(false) { return Err(format!("destination path '{name}' already exists and is not an empty directory.")) }
                say!(self, "Cloning into '{name}'...");
                let repo = ops::clone(&url, &target, true)?;
                if let Some(b) = self.value(&["-b", "--branch"]) { ops::checkout(&repo, &b, false, false)? }
                Ok(0)
            }
            "config" => self.config(args),
            "status" => self.status(args),
            "diff" => self.diff(args),
            "add" => {
                self.split(args, &[], &["-A", "--all", "-u", "--update", "-v", "--verbose", "-f", "--force", "-N", "--intent-to-add"])?;
                let repo = self.repo()?;
                let mut typed = std::mem::take(&mut self.values);
                typed.append(&mut self.paths);
                if typed.is_empty() && !self.has(&["-A", "--all", "-u", "--update"]) { return Err("Nothing specified, nothing added.".into()) }
                let mut index = repo.index().map_err(e)?;
                let mut specs = Vec::new();
                for t in &typed {
                    let p = self.relative(&repo, t)?;
                    let exists = self.folder.join(t).symlink_metadata().is_ok();
                    let known = tracked(&index, &p) || index.iter().any(|x| x.path.starts_with(format!("{p}/").as_bytes()));
                    if !exists && !known && !t.contains('*') { return Err(format!("pathspec '{t}' did not match any files")) }
                    if exists && !p.is_empty() && !known && !self.has(&["-f", "--force"]) && repo.is_path_ignored(&p).unwrap_or(false) { return Err(format!("{p} is ignored by one of your .gitignore files (use -f to add it)")) }
                    specs.push(if p.is_empty() { "*".to_string() } else { p });
                }
                if specs.is_empty() { specs.push("*".into()) }
                let flag = if self.has(&["-f", "--force"]) { git2::IndexAddOption::FORCE } else { git2::IndexAddOption::DEFAULT };
                if !self.has(&["-u", "--update"]) { index.add_all(&specs, flag, None).map_err(e)? }
                index.update_all(&specs, None).map_err(e)?;
                index.write().map_err(e)?;
                Ok(0)
            }
            "commit" => {
                self.split(args, &["-m", "--message", "-F", "--file", "--author", "--date"], &["-a", "--all", "--amend", "--no-edit", "-q", "--quiet", "--allow-empty", "--no-verify", "-n", "--no-gpg-sign", "-s", "--signoff", "-v"])?;
                if self.has(&["--author", "--date"]) { return Err("--author and --date are not supported by the git in CodexDEV".into()) }
                let repo = self.repo()?;
                if self.has(&["-a", "--all"]) { let mut i = repo.index().map_err(e)?; i.update_all(["*"], None).map_err(e)?; i.write().map_err(e)? }
                let mut message = self.options.iter().filter_map(|o| o.split_once('=').filter(|(n, _)| ["-m", "--message"].contains(n)).map(|x| x.1.to_string())).collect::<Vec<_>>().join("\n\n");
                if let Some(f) = self.value(&["-F", "--file"]) { message = std::fs::read_to_string(self.folder.join(&f)).map_err(|x| format!("could not read log file '{f}': {x}"))? }
                let amend = self.has(&["--amend"]);
                if message.trim().is_empty() && !amend { return Err("no editor is available: give the message with -m".into()) }
                let staged = ops::diff(&repo, true, &[])?;
                if self.has(&["-s", "--signoff"]) { let w = ops::signature(&repo)?; message = format!("{}\n\nSigned-off-by: {} <{}>\n", message.trim_end(), w.name().unwrap_or(""), w.email().unwrap_or("")) }
                if staged.deltas().len() == 0 && !amend && repo.state() == git2::RepositoryState::Clean {
                    if !self.has(&["--allow-empty"]) { self.options.clear(); self.values.clear(); self.status(&[])?; return Ok(1) }
                    let head = repo.head().and_then(|h| h.peel_to_commit()).map_err(e)?;
                    let w = ops::signature(&repo)?;
                    repo.commit(Some("HEAD"), &w, &w, &format!("{message}\n"), &head.tree().map_err(e)?, &[&head]).map_err(e)?;
                    return Ok(0);
                }
                let first = repo.head().is_err();
                let id = ops::commit(&repo, &message, amend)?;
                if !self.has(&["-q", "--quiet"]) {
                    let commit = repo.find_commit(id).map_err(e)?;
                    say!(self, "[{}{} {}] {}", ops::head_name(&repo).0, if first { " (root-commit)" } else { "" }, &id.to_string()[..7], commit.summary().ok().flatten().unwrap_or(""));
                    self.short_stat(&ops::commit_diff(&repo, &commit)?)?;
                }
                Ok(0)
            }
            "log" => self.log(args),
            "show" => {
                self.split(args, &["--format", "--pretty"], &["--stat", "--name-only", "--name-status", "--oneline", "-s", "--no-patch", "--no-color", "-p", "--patch", "--abbrev-commit"])?;
                let repo = self.repo()?;
                let what = self.values.first().cloned().unwrap_or("HEAD".into());
                if let Some((revision, path)) = what.split_once(':') {
                    let tree = repo.revparse_single(revision).and_then(|o| o.peel_to_tree()).map_err(e)?;
                    let path = if path.starts_with("./") { self.relative(&repo, path)? } else { path.to_string() };
                    let blob = tree.get_path(Path::new(&path)).and_then(|t| t.to_object(&repo)).and_then(|o| o.peel_to_blob()).map_err(|_| format!("path '{path}' does not exist in '{revision}'"))?;
                    self.out.write_all(blob.content()).map_err(|_| String::new())?;
                    return Ok(0);
                }
                let commit = repo.revparse_single(&what).and_then(|o| o.peel_to_commit()).map_err(|_| format!("ambiguous argument '{what}': unknown revision"))?;
                self.print_commit(&repo, &commit)?;
                if !self.has(&["-s", "--no-patch"]) { let d = ops::commit_diff(&repo, &commit)?; if !self.has(&["--oneline"]) { say!(self, "") } self.print_diff(&d)? }
                Ok(0)
            }
            "branch" => self.branch(args),
            "checkout" | "switch" => {
                self.split(args, &["-b", "-B", "-c", "--create", "--orphan"], &["-f", "--force", "-q", "--quiet", "--detach", "--track", "-t"])?;
                let repo = self.repo()?;
                if self.has(&["-B", "--orphan"]) { return Err("-B and --orphan are not supported by the git in CodexDEV".into()) }
                let force = self.has(&["-f", "--force"]);
                if let Some(name) = self.value(&["-b", "-c", "--create"]) {
                    if let Some(start) = self.values.first() {
                        let commit = repo.revparse_single(start).and_then(|o| o.peel_to_commit()).map_err(e)?;
                        repo.branch(&name, &commit, false).map_err(e)?;
                        ops::checkout(&repo, &name, false, force)?;
                    } else { ops::checkout(&repo, &name, true, force)? }
                    if !self.has(&["-q", "--quiet"]) { say!(self, "Switched to a new branch '{name}'") }
                    return Ok(0);
                }
                if command == "checkout" {
                    let known = |v: &String| v == "-" || repo.revparse_single(v).is_ok() || repo.find_branch(&format!("origin/{v}"), BranchType::Remote).is_ok();
                    let mut source = None;
                    if !self.paths.is_empty() { source = self.values.first().cloned() } else if self.values.len() > 1 || self.values.first().is_some_and(|v| !known(v)) {
                        let mut v = std::mem::take(&mut self.values);
                        if v.len() > 1 && known(&v[0]) && !self.folder.join(&v[0]).exists() { source = Some(v.remove(0)) }
                        self.paths = v;
                    }
                    if !self.paths.is_empty() { let paths = std::mem::take(&mut self.paths); return self.restore(&repo, source, &paths) }
                }
                let mut name = self.values.first().cloned().ok_or("missing branch or commit argument")?;
                if name == "-" { name = "@{-1}".into() }
                if name == "@{-1}" { name = repo.revparse_ext(&name).ok().and_then(|x| x.1.and_then(|r| r.shorthand().ok().map(String::from))).ok_or("no previous branch")? }
                if self.has(&["--detach"]) { name = repo.revparse_single(&name).and_then(|o| o.peel_to_commit()).map_err(e)?.id().to_string() }
                ops::checkout(&repo, &name, false, force)?;
                if !self.has(&["-q", "--quiet"]) { let (n, detached) = ops::head_name(&repo); if detached { say!(self, "HEAD is now at {n}") } else { say!(self, "Switched to branch '{n}'") } }
                Ok(0)
            }
            "restore" => {
                self.split(args, &["-s", "--source"], &["-S", "--staged", "-W", "--worktree", "-q", "--quiet"])?;
                let repo = self.repo()?;
                let mut paths = std::mem::take(&mut self.values);
                paths.append(&mut self.paths);
                if paths.is_empty() { return Err("you must specify path(s) to restore".into()) }
                let staged = self.has(&["-S", "--staged"]);
                let source = self.value(&["-s", "--source"]);
                if staged {
                    let relative = self.relatives(&repo, &paths)?;
                    if relative.iter().any(|p| p.is_empty()) { ops::unstage(&repo, &[])? } else { ops::unstage(&repo, &self.expand(&repo, &relative)?)? }
                    if !self.has(&["-W", "--worktree"]) { return Ok(0) }
                }
                self.restore(&repo, source, &paths)
            }
            "reset" => {
                self.split(args, &[], &["--hard", "--soft", "--mixed", "-q", "--quiet"])?;
                let repo = self.repo()?;
                let revisions = self.revisions(&repo)?;
                if !self.paths.is_empty() { let p = self.relatives(&repo, &self.paths.clone())?; let p = if p.iter().any(|x| x.is_empty()) { vec![] } else { self.expand(&repo, &p)? }; ops::unstage(&repo, &p)?; return Ok(0) }
                if repo.head().is_err() { ops::unstage(&repo, &[])?; return Ok(0) }
                let target = repo.revparse_single(revisions.first().map(String::as_str).unwrap_or("HEAD")).and_then(|o| o.peel(ObjectType::Commit)).map_err(e)?;
                let kind = if self.has(&["--hard"]) { ResetType::Hard } else if self.has(&["--soft"]) { ResetType::Soft } else { ResetType::Mixed };
                repo.reset(&target, kind, None).map_err(e)?;
                if kind == ResetType::Hard { let c = target.peel_to_commit().map_err(e)?; say!(self, "HEAD is now at {} {}", &c.id().to_string()[..7], c.summary().ok().flatten().unwrap_or("")) }
                Ok(0)
            }
            "rm" => {
                self.split(args, &[], &["-r", "-f", "--force", "--cached", "-q", "--quiet"])?;
                let repo = self.repo()?;
                let mut typed = std::mem::take(&mut self.values);
                typed.append(&mut self.paths);
                if typed.is_empty() { return Err("No pathspec was given. Which files should I remove?".into()) }
                let mut index = repo.index().map_err(e)?;
                for t in &typed {
                    let p = self.relative(&repo, t)?;
                    let is_folder = !tracked(&index, &p);
                    let files: Vec<String> = index.iter().map(|x| String::from_utf8_lossy(&x.path).into_owned()).filter(|x| *x == p || (is_folder && (p.is_empty() || x.starts_with(&format!("{p}/"))))).collect();
                    if files.is_empty() { return Err(format!("pathspec '{t}' did not match any files")) }
                    if is_folder && !self.has(&["-r"]) { return Err(format!("not removing '{t}' recursively without -r")) }
                    for f in files {
                        if !self.has(&["--cached"]) {
                            let changed = repo.status_file(Path::new(&f)).map_err(e)?;
                            if !changed.is_empty() && !self.has(&["-f", "--force"]) && !changed.contains(git2::Status::WT_DELETED) { return Err(format!("'{f}' has local modifications (use -f to force removal)")) }
                            let _ = std::fs::remove_file(self.root(&repo)?.join(&f));
                        }
                        index.remove_path(Path::new(&f)).map_err(e)?;
                        if !self.has(&["-q", "--quiet"]) { say!(self, "rm '{f}'") }
                    }
                }
                index.write().map_err(e)?;
                Ok(0)
            }
            "mv" => {
                self.split(args, &[], &["-f", "--force", "-v"])?;
                let repo = self.repo()?;
                let [from, to] = self.values.as_slice() else { return Err("usage: git mv <source> <destination>".into()) };
                let (source, mut target) = (self.folder.join(from), self.folder.join(to));
                if target.is_dir() { target.push(source.file_name().ok_or("bad source")?) }
                if target.exists() && !self.has(&["-f", "--force"]) { return Err(format!("destination exists, source={from}, destination={to}")) }
                std::fs::rename(&source, &target).map_err(|x| format!("renaming '{from}' failed: {x}"))?;
                let (a, b) = (self.relative(&repo, from)?, self.relative(&repo, &target.to_string_lossy())?);
                let mut index = repo.index().map_err(e)?;
                index.update_all([&a], None).and_then(|_| index.add_all([&b], git2::IndexAddOption::FORCE, None)).and_then(|_| index.write()).map_err(e)?;
                Ok(0)
            }
            "ls-files" => {
                self.split(args, &[], &["-c", "--cached", "-o", "--others", "--exclude-standard", "-m", "--modified", "-z"])?;
                let repo = self.repo()?;
                let mut names = Vec::new();
                if self.has(&["-o", "--others", "-m", "--modified"]) {
                    let want = if self.has(&["-m", "--modified"]) { 'M' } else { '?' };
                    names.extend(ops::entries(&repo, true)?.into_iter().filter(|x| x.unstaged == want).map(|x| x.path));
                }
                if self.has(&["-c", "--cached"]) || !self.has(&["-o", "--others", "-m", "--modified"]) { names.extend(repo.index().map_err(e)?.iter().map(|x| String::from_utf8_lossy(&x.path).into_owned())) }
                let mut wanted = std::mem::take(&mut self.values);
                wanted.append(&mut self.paths);
                if wanted.is_empty() { wanted.push(".".into()) }
                let wanted = self.relatives(&repo, &wanted)?;
                let here = self.relative(&repo, ".")?;
                names.sort();
                for n in names.iter().filter(|n| wanted.iter().any(|w| w.is_empty() || *n == w || n.starts_with(&format!("{w}/")))) {
                    let shown = n.strip_prefix(&format!("{here}/")).unwrap_or(n);
                    if self.has(&["-z"]) { write!(self.out, "{shown}\0").map_err(|_| String::new())? } else { say!(self, "{}", quoted(shown, false)) }
                }
                Ok(0)
            }
            "rev-parse" => self.rev_parse(args),
            "remote" => {
                self.split(args, &[], &["-v", "--verbose"])?;
                let repo = self.repo()?;
                let v: Vec<&str> = self.values.iter().map(String::as_str).collect();
                match v.as_slice() {
                    [] => for name in repo.remotes().map_err(e)?.iter().flatten() {
                        if self.has(&["-v", "--verbose"]) { let u = repo.find_remote(name).ok().and_then(|r| r.url().ok().map(ops::without_password)).unwrap_or_default(); say!(self, "{name}\t{u} (fetch)\n{name}\t{u} (push)") } else { say!(self, "{name}") }
                    },
                    ["add", name, url] => { if repo.find_remote(name).is_ok() { return Err(format!("remote {name} already exists.")) } ops::set_remote(&repo, name, url)? }
                    ["set-url", name, url] => { repo.find_remote(name).map_err(|_| format!("No such remote '{name}'"))?; ops::set_remote(&repo, name, url)? }
                    ["get-url", name] => { let u = repo.find_remote(name).map_err(|_| format!("No such remote '{name}'"))?.url().map(ops::without_password).map_err(e)?; say!(self, "{u}") }
                    ["remove" | "rm", name] => repo.remote_delete(name).map_err(e)?,
                    _ => return Err("this form of git remote is not supported by the git in CodexDEV".into()),
                }
                Ok(0)
            }
            "fetch" => {
                self.split(args, &["--depth"], &["-q", "--quiet", "--all", "-p", "--prune", "--tags", "-t"])?;
                let repo = self.repo()?;
                ops::fetch(&repo, self.values.first().map(String::as_str).unwrap_or("origin"), true)?;
                Ok(0)
            }
            "pull" => {
                self.split(args, &[], &["-q", "--quiet", "--ff-only", "--no-rebase", "--no-edit", "--ff"])?;
                let repo = self.repo()?;
                if self.has(&["--ff-only"]) {
                    ops::fetch(&repo, "origin", true)?;
                    if let Some((_, ahead, behind)) = ops::upstream(&repo) { if ahead > 0 && behind > 0 { return Err("Not possible to fast-forward, aborting.".into()) } }
                }
                let result = ops::pull(&repo, true)?;
                self.merged(&repo, &result)
            }
            "merge" => {
                self.split(args, &["-m"], &["--no-edit", "--ff", "--ff-only", "--abort", "-q"])?;
                let repo = self.repo()?;
                if self.has(&["--abort"]) { let head = repo.head().and_then(|h| h.peel(ObjectType::Commit)).map_err(e)?; repo.reset(&head, ResetType::Hard, None).and_then(|_| repo.cleanup_state()).map_err(e)?; return Ok(0) }
                let name = self.values.first().ok_or("No commit specified")?.clone();
                let id = repo.revparse_single(&name).and_then(|o| o.peel_to_commit()).map_err(|_| format!("{name} - not something we can merge"))?.id();
                if self.has(&["--ff-only"]) { let t = repo.find_annotated_commit(id).map_err(e)?; let a = repo.merge_analysis(&[&t]).map_err(e)?.0; if !a.is_fast_forward() && !a.is_up_to_date() { return Err("Not possible to fast-forward, aborting.".into()) } }
                let result = ops::merge(&repo, id, &format!("branch '{name}'"))?;
                self.merged(&repo, &result)
            }
            "push" => {
                self.split(args, &[], &["-u", "--set-upstream", "-f", "--force", "--force-with-lease", "-q", "--quiet", "--tags", "-d", "--delete"])?;
                if self.has(&["--force-with-lease", "--tags"]) { return Err("--force-with-lease and --tags are not supported by the git in CodexDEV".into()) }
                let repo = self.repo()?;
                let spec = self.values.get(1).map(|s| if self.has(&["-d", "--delete"]) { format!(":{s}") } else { s.clone() });
                let result = ops::push(&repo, self.values.first().map(String::as_str), spec.as_deref(), self.has(&["-f", "--force"]), self.has(&["-u", "--set-upstream"]) || self.values.is_empty(), true)?;
                if !self.has(&["-q", "--quiet"]) { say!(self, "   {result}") }
                Ok(0)
            }
            "tag" => {
                self.split(args, &["-m"], &["-a", "-l", "--list", "-d", "--delete"])?;
                let repo = self.repo()?;
                match self.values.first().cloned() {
                    None => for t in repo.tag_names(None).map_err(e)?.iter().flatten() { say!(self, "{t}") },
                    Some(t) if self.has(&["-d", "--delete"]) => repo.tag_delete(&t).map_err(e)?,
                    Some(t) => {
                        let target = repo.revparse_single(self.values.get(1).map(String::as_str).unwrap_or("HEAD")).map_err(e)?;
                        if let Some(m) = self.value(&["-m"]) { repo.tag(&t, &target, &ops::signature(&repo)?, &m, false).map_err(e)?; } else { repo.tag_lightweight(&t, &target, false).map_err(e)?; }
                    }
                }
                Ok(0)
            }
            "stash" => {
                self.split(args, &["-m"], &["-u", "--include-untracked", "-q", "--quiet"])?;
                let mut repo = self.repo()?;
                let action = self.values.first().cloned().unwrap_or("push".into());
                let index = self.values.get(1).map(|v| v.trim_start_matches("stash@{").trim_end_matches('}').parse::<usize>().map_err(|_| format!("{v} is not a valid reference"))).transpose()?.unwrap_or(0);
                match action.as_str() {
                    "push" | "save" => {
                        let who = ops::signature(&repo)?;
                        let flags = if self.has(&["-u", "--include-untracked"]) { Some(git2::StashFlags::INCLUDE_UNTRACKED) } else { None };
                        let branch = ops::head_name(&repo).0;
                        match repo.stash_save2(&who, self.value(&["-m"]).as_deref(), flags) {
                            Ok(_) => say!(self, "Saved working directory and index state on {branch}"),
                            Err(x) if x.code() == git2::ErrorCode::NotFound => say!(self, "No local changes to save"),
                            Err(x) => return Err(e(x)),
                        }
                    }
                    "pop" => repo.stash_pop(index, None).map_err(e)?,
                    "apply" => repo.stash_apply(index, None).map_err(e)?,
                    "drop" => repo.stash_drop(index).map_err(e)?,
                    "list" => { let mut lines = Vec::new(); repo.stash_foreach(|i, m, _| { lines.push(format!("stash@{{{i}}}: {m}")); true }).map_err(e)?; for l in lines { say!(self, "{l}") } }
                    other => return Err(format!("git stash {other} is not supported by the git in CodexDEV")),
                }
                Ok(0)
            }
            other => Err(format!("'{other}' is not supported by the git in CodexDEV. Supported: {COMMANDS}")),
        }
    }

    fn merged(&mut self, repo: &Repository, result: &str) -> Result<i32> {
        match result {
            "current" => say!(self, "Already up to date."),
            "fast-forward" => say!(self, "Fast-forward"),
            "merged" => say!(self, "Merge made by the 'recursive' strategy."),
            _ => {
                for x in ops::entries(repo, true)?.iter().filter(|x| x.conflict) { say!(self, "CONFLICT (content): Merge conflict in {}", x.path) }
                say!(self, "Automatic merge failed; fix conflicts and then commit the result.");
                return Ok(1);
            }
        }
        Ok(0)
    }

    /// Folders become the files that differ in them.
    fn expand(&self, repo: &Repository, paths: &[String]) -> Result<Vec<String>> {
        let all = ops::entries(repo, true)?;
        let mut out = Vec::new();
        for p in paths {
            let inside: Vec<_> = all.iter().filter(|x| x.path.starts_with(&format!("{p}/"))).map(|x| x.path.clone()).collect();
            if inside.is_empty() { out.push(p.clone()) } else { out.extend(inside) }
        }
        Ok(out)
    }

    fn restore(&mut self, repo: &Repository, source: Option<String>, paths: &[String]) -> Result<i32> {
        let mut options = git2::build::CheckoutBuilder::new();
        options.force();
        let index = repo.index().map_err(e)?;
        let tree = source.as_ref().map(|s| repo.revparse_single(s).and_then(|o| o.peel_to_tree()).map_err(|_| format!("could not resolve '{s}'"))).transpose()?;
        for t in paths {
            let p = self.relative(repo, t)?;
            let found = p.is_empty() || match &tree { Some(tree) => tree.get_path(Path::new(&p)).is_ok(), None => tracked(&index, &p) || index.iter().any(|x| x.path.starts_with(format!("{p}/").as_bytes())) };
            if !found { return Err(format!("pathspec '{t}' did not match any file(s) known to git")) }
            options.path(if p.is_empty() { "*" } else { &p }).map_err(e)?;
        }
        match tree { Some(tree) => repo.checkout_tree(tree.as_object(), Some(&mut options)), None => repo.checkout_index(None, Some(&mut options)) }.map_err(e)?;
        Ok(0)
    }

    fn config(&mut self, args: &[String]) -> Result<i32> {
        self.split(args, &[], &["--global", "--local", "--get", "--unset", "-l", "--list", "--add", "--bool"])?;
        let global = self.has(&["--global"]);
        let mut config = if global { ops::global_config()? } else { match self.repo() { Ok(r) => r.config().map_err(e)?, Err(_) if self.values.len() < 2 => git2::Config::open_default().map_err(e)?, Err(x) => return Err(x) } };
        if self.has(&["-l", "--list"]) {
            let mut lines = Vec::new();
            config.entries(None).map_err(e)?.for_each(|x| lines.push(format!("{}={}", x.name().unwrap_or(""), x.value().unwrap_or("")))).map_err(e)?;
            for l in lines { say!(self, "{l}") }
            return Ok(0);
        }
        match self.values.as_slice() {
            [name] if self.has(&["--unset"]) => config.remove(name).map_err(e)?,
            [name] => match config.snapshot().and_then(|c| c.get_string(name)) { Ok(v) => say!(self, "{v}"), Err(_) => return Ok(1) },
            [name, value] => { let mut target = if global { config } else { config.open_level(git2::ConfigLevel::Local).map_err(e)? }; target.set_str(name, value).map_err(e)? }
            _ => return Err("usage: git config [--global] <name> [<value>]".into()),
        }
        Ok(0)
    }

    fn status(&mut self, args: &[String]) -> Result<i32> {
        self.split(args, &["-u", "--untracked-files"], &["-s", "--short", "--porcelain", "-b", "--branch", "--ahead-behind", "-z"])?;
        let repo = self.repo()?;
        let all = self.value(&["-u", "--untracked-files"]).as_deref() == Some("all");
        let mut entries = ops::entries(&repo, all)?;
        let mut typed = std::mem::take(&mut self.values);
        typed.append(&mut self.paths);
        let wanted: Vec<_> = self.relatives(&repo, &typed)?;
        if !wanted.is_empty() && !wanted.iter().any(|p| p.is_empty()) {
            // A new folder is one entry ("x/"), so a path inside it needs the full list.
            if entries.iter().any(|x| x.path.ends_with('/') && wanted.iter().any(|p| p.len() > x.path.len() && p.starts_with(&x.path))) { entries = ops::entries(&repo, true)? }
            let spec = git2::Pathspec::new(&wanted).map_err(e)?;
            entries.retain(|x| spec.matches_path(Path::new(x.path.trim_end_matches('/')), git2::PathspecFlags::DEFAULT));
        }
        let (branch, detached) = ops::head_name(&repo);
        let up = ops::upstream(&repo);
        if self.has(&["-s", "--short", "--porcelain", "-z"]) {
            let end = if self.has(&["-z"]) { "\0" } else { "\n" };
            if self.has(&["-b", "--branch"]) {
                let follow = up.map(|(n, a, b)| format!("...{n}{}", match (a, b) { (0, 0) => String::new(), (a, 0) => format!(" [ahead {a}]"), (0, b) => format!(" [behind {b}]"), (a, b) => format!(" [ahead {a}, behind {b}]") })).unwrap_or_default();
                write!(self.out, "## {}{follow}{end}", if detached { "HEAD (no branch)".into() } else if repo.head().is_err() { format!("No commits yet on {branch}") } else { branch }).map_err(|_| String::new())?;
            }
            for x in &entries {
                let (a, b) = if x.conflict { ('U', 'U') } else if x.unstaged == '?' && x.staged == ' ' { ('?', '?') } else { (x.staged, x.unstaged) };
                let name = match &x.from {
                    // -z: new name first, then the old one
                    Some(old) if self.has(&["-z"]) => format!("{}\0{old}", x.path),
                    None if self.has(&["-z"]) => x.path.clone(),
                    Some(old) => format!("{} -> {}", quoted(old, true), quoted(&x.path, true)),
                    None => quoted(&x.path, true),
                };
                write!(self.out, "{a}{b} {name}{end}").map_err(|_| String::new())?;
            }
            return Ok(0);
        }
        if detached { say!(self, "HEAD detached at {branch}") } else { say!(self, "On branch {branch}") }
        if let Some((n, a, b)) = up {
            match (a, b) { (0, 0) => say!(self, "Your branch is up to date with '{n}'."), (a, 0) => say!(self, "Your branch is ahead of '{n}' by {a} commit(s)."), (0, b) => say!(self, "Your branch is behind '{n}' by {b} commit(s)."), (a, b) => say!(self, "Your branch and '{n}' have diverged: {a} and {b} different commits.") }
        }
        if repo.head().is_err() { say!(self, "\nNo commits yet") }
        let word = |c| match c { 'A' => "new file:   ", 'D' => "deleted:    ", 'R' => "renamed:    ", 'T' => "typechange: ", _ => "modified:   " };
        let staged: Vec<_> = entries.iter().filter(|x| x.staged != ' ' && !x.conflict).collect();
        if !staged.is_empty() { say!(self, "\nChanges to be committed:"); for x in &staged { say!(self, "\t{}{}", word(x.staged), x.path) } }
        let conflicts: Vec<_> = entries.iter().filter(|x| x.conflict).collect();
        if !conflicts.is_empty() { say!(self, "\nUnmerged paths:"); for x in &conflicts { say!(self, "\tboth modified:   {}", x.path) } }
        let changed: Vec<_> = entries.iter().filter(|x| !matches!(x.unstaged, ' ' | '?') && !x.conflict).collect();
        if !changed.is_empty() { say!(self, "\nChanges not staged for commit:"); for x in &changed { say!(self, "\t{}{}", word(x.unstaged), x.path) } }
        let new: Vec<_> = entries.iter().filter(|x| x.unstaged == '?' && x.staged == ' ').collect();
        if !new.is_empty() { say!(self, "\nUntracked files:"); for x in &new { say!(self, "\t{}", x.path) } }
        if entries.is_empty() { say!(self, "nothing to commit, working tree clean") }
        else if staged.is_empty() { say!(self, "\nno changes added to commit (use \"git add\")") }
        Ok(0)
    }

    fn short_stat(&mut self, diff: &Diff) -> Result<()> {
        let text = diff.stats().and_then(|s| s.to_buf(DiffStatsFormat::SHORT, 80)).map_err(e)?;
        self.out.write_all(&text).map_err(|_| String::new())
    }

    fn print_diff(&mut self, diff: &Diff) -> Result<()> {
        if self.has(&["--stat", "--shortstat", "--numstat"]) {
            let format = if self.has(&["--stat"]) { DiffStatsFormat::FULL } else if self.has(&["--numstat"]) { DiffStatsFormat::NUMBER } else { DiffStatsFormat::SHORT };
            let text = diff.stats().and_then(|s| s.to_buf(format, 80)).map_err(e)?;
            return self.out.write_all(&text).map_err(|_| String::new());
        }
        let format = if self.has(&["--name-only"]) { DiffFormat::NameOnly } else if self.has(&["--name-status"]) { DiffFormat::NameStatus } else {
            let text = ops::patch(diff)?;
            return self.out.write_all(&text).map_err(|_| String::new());
        };
        let mut text = Vec::new();
        diff.print(format, |_, _, l| { text.extend_from_slice(l.content()); true }).map_err(e)?;
        self.out.write_all(&text).map_err(|_| String::new())
    }

    fn diff(&mut self, args: &[String]) -> Result<i32> {
        self.split(args, &["-U", "--unified"], &["--cached", "--staged", "--stat", "--shortstat", "--numstat", "--name-only", "--name-status", "--no-color", "--color", "--exit-code", "--quiet", "--check", "--no-ext-diff", "--minimal", "-w", "--ignore-all-space", "--no-index", "--no-renames", "-p", "--patch"])?;
        if self.has(&["--check", "--no-index"]) { return Err("--check and --no-index are not supported by the git in CodexDEV (use diff -u)".into()) }
        let repo = self.repo()?;
        let revisions = self.revisions(&repo)?;
        let paths = self.relatives(&repo, &self.paths.clone())?;
        let mut options = git2::DiffOptions::new();
        if self.has(&["-w", "--ignore-all-space"]) { options.ignore_whitespace(true); }
        if let Some(n) = self.value(&["-U", "--unified"]) { options.context_lines(n.parse().map_err(|_| "bad -U value")?); }
        for p in paths.iter().filter(|p| !p.is_empty()) { options.pathspec(p).map_err(e)?; }
        let tree = |s: &str| repo.revparse_single(if s.is_empty() { "HEAD" } else { s }).and_then(|o| o.peel_to_tree()).map_err(|_| format!("bad revision '{s}'"));
        let mut diff = match revisions.as_slice() {
            [] if self.has(&["--cached", "--staged"]) => { let t = repo.head().ok().and_then(|h| h.peel_to_tree().ok()); repo.diff_tree_to_index(t.as_ref(), None, Some(&mut options)) }
            [] => repo.diff_index_to_workdir(None, Some(&mut options)),
            [r] if r.contains("...") => {
                let (a, b) = r.split_once("...").unwrap();
                let id = |s: &str| repo.revparse_single(if s.is_empty() { "HEAD" } else { s }).and_then(|o| o.peel_to_commit()).map(|c| c.id()).map_err(e);
                let base = repo.merge_base(id(a)?, id(b)?).and_then(|x| repo.find_commit(x)).and_then(|c| c.tree()).map_err(e)?;
                repo.diff_tree_to_tree(Some(&base), Some(&tree(b)?), Some(&mut options))
            }
            [r] if r.contains("..") => { let (a, b) = r.split_once("..").unwrap(); repo.diff_tree_to_tree(Some(&tree(a)?), Some(&tree(b)?), Some(&mut options)) }
            [r] if self.has(&["--cached", "--staged"]) => repo.diff_tree_to_index(Some(&tree(r)?), None, Some(&mut options)),
            [r] => repo.diff_tree_to_workdir_with_index(Some(&tree(r)?), Some(&mut options)),
            [a, b] => repo.diff_tree_to_tree(Some(&tree(a)?), Some(&tree(b)?), Some(&mut options)),
            _ => return Err("too many revisions".into()),
        }.map_err(e)?;
        if !self.has(&["--no-renames"]) { diff.find_similar(None).map_err(e)? }
        let changed = diff.deltas().len() > 0;
        if !self.has(&["--quiet"]) { self.print_diff(&diff)? }
        Ok((changed && self.has(&["--exit-code", "--quiet"])) as i32)
    }

    fn log(&mut self, args: &[String]) -> Result<i32> {
        // -5 means -n 5
        let args: Vec<String> = args.iter().map(|a| match a.strip_prefix('-') { Some(n) if !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()) => format!("--max-count={n}"), _ => a.clone() }).collect();
        self.split(&args, &["-n", "--max-count", "--format", "--pretty", "--author", "--grep", "--skip"], &["--oneline", "--stat", "--name-only", "--name-status", "-p", "--patch", "--all", "--no-color", "--decorate", "--no-decorate", "--reverse", "--abbrev-commit", "--graph", "--no-merges", "--follow", "--first-parent"])?;
        let repo = self.repo()?;
        if repo.head().is_err() { return Err(format!("your current branch '{}' does not have any commits yet", ops::head_name(&repo).0)) }
        let revisions = self.revisions(&repo)?;
        let paths = self.relatives(&repo, &self.paths.clone())?;
        let mut walk = repo.revwalk().map_err(e)?;
        walk.set_sorting(git2::Sort::TIME | git2::Sort::TOPOLOGICAL).map_err(e)?;
        if self.has(&["--first-parent"]) { walk.simplify_first_parent().map_err(e)? }
        if self.has(&["--all"]) { walk.push_glob("refs/*").map_err(e)? }
        for r in &revisions { if let Some((a, b)) = r.split_once("..") { walk.push_range(&format!("{}..{}", if a.is_empty() { "HEAD" } else { a }, if b.is_empty() { "HEAD" } else { b })).map_err(e)? } else { walk.push(repo.revparse_single(r).and_then(|o| o.peel_to_commit()).map_err(e)?.id()).map_err(e)? } }
        if revisions.is_empty() && !self.has(&["--all"]) { walk.push_head().map_err(e)? }
        let limit = self.value(&["-n", "--max-count"]).map(|n| n.parse::<usize>().map_err(|_| format!("'{n}' is not a number"))).transpose()?.unwrap_or(usize::MAX);
        let skip = self.value(&["--skip"]).and_then(|n| n.parse().ok()).unwrap_or(0usize);
        let (author, grep) = (self.value(&["--author"]), self.value(&["--grep"]));
        let mut found = Vec::new();
        for id in walk {
            if found.len() >= limit.saturating_add(skip) { break }
            let c = repo.find_commit(id.map_err(e)?).map_err(e)?;
            if self.has(&["--no-merges"]) && c.parent_count() > 1 { continue }
            if let Some(a) = &author { if !c.author().to_string().contains(a.as_str()) { continue } }
            if let Some(g) = &grep { if !String::from_utf8_lossy(c.message_bytes()).contains(g.as_str()) { continue } }
            if paths.iter().any(|p| !p.is_empty()) {
                let mut o = git2::DiffOptions::new();
                for p in &paths { o.pathspec(p).map_err(e)?; }
                let parent = c.parent(0).ok().and_then(|p| p.tree().ok());
                if repo.diff_tree_to_tree(parent.as_ref(), Some(&c.tree().map_err(e)?), Some(&mut o)).map_err(e)?.deltas().len() == 0 { continue }
            }
            found.push(c.id());
        }
        let mut found: Vec<_> = found.into_iter().skip(skip).collect();
        if self.has(&["--reverse"]) { found.reverse() }
        let compact = self.has(&["--oneline", "--format"]) || self.value(&["--pretty"]).is_some();
        for (i, id) in found.iter().enumerate() {
            let c = repo.find_commit(*id).map_err(e)?;
            if i > 0 && !compact { say!(self, "") }
            self.print_commit(&repo, &c)?;
            if self.has(&["--stat", "--name-only", "--name-status", "-p", "--patch"]) { if !self.has(&["--oneline"]) { say!(self, "") } self.print_diff(&ops::commit_diff(&repo, &c)?)? }
        }
        Ok(0)
    }

    fn print_commit(&mut self, repo: &Repository, c: &git2::Commit) -> Result<()> {
        let id = c.id().to_string();
        let summary = c.summary_bytes().map(|b| String::from_utf8_lossy(b).into_owned()).unwrap_or_default();
        let a = c.author();
        let name = String::from_utf8_lossy(a.name_bytes()).into_owned();
        let mail = String::from_utf8_lossy(a.email_bytes()).into_owned();
        let format = self.value(&["--format", "--pretty"]).map(|f| f.trim_start_matches("format:").trim_start_matches("tformat:").to_string());
        if self.has(&["--oneline"]) || format.as_deref() == Some("oneline") {
            let refs = self.decorations(repo, c.id());
            say!(self, "{}{} {summary}", &id[..7], if refs.is_empty() { String::new() } else { format!(" ({refs})") });
            return Ok(());
        }
        if let Some(f) = format.filter(|f| f.contains('%')) {
            let body = String::from_utf8_lossy(c.message_bytes()).split_once("\n\n").map(|x| x.1.to_string()).unwrap_or_default();
            let full = String::from_utf8_lossy(c.message_bytes()).into_owned();
            let (mut text, mut rest) = (String::new(), f.as_str());
            while let Some(at) = rest.find('%') {
                text.push_str(&rest[..at]);
                rest = &rest[at + 1..];
                let table: [(&str, String); 20] = [("an", name.clone()), ("ae", mail.clone()), ("ad", date(&a.when())), ("aI", iso(&a.when())), ("ai", iso(&a.when())), ("as", iso(&a.when())[..10].into()), ("at", a.when().seconds().to_string()), ("ar", ago(&a.when())), ("cn", String::from_utf8_lossy(c.committer().name_bytes()).into()), ("cd", date(&c.committer().when())), ("cr", ago(&c.committer().when())), ("ct", c.committer().when().seconds().to_string()), ("H", id.clone()), ("h", id[..7].into()), ("s", summary.clone()), ("b", body.clone()), ("B", full.clone()), ("n", "\n".into()), ("P", c.parent_ids().map(|p| p.to_string()).collect::<Vec<_>>().join(" ")), ("d", { let r = self.names(repo, c.id()); if r.is_empty() { r } else { format!(" ({r})") } })];
                if let Some((k, v)) = table.iter().find(|(k, _)| rest.starts_with(k)) { text.push_str(v); rest = &rest[k.len()..] }
                else if rest.starts_with("C(") { rest = rest.split_once(')').map(|x| x.1).unwrap_or("") }
                else if let Some(k) = ["Creset", "Cred", "Cgreen", "Cblue"].iter().find(|k| rest.starts_with(*k)) { rest = &rest[k.len()..] }
                else if rest.starts_with("x09") { text.push('\t'); rest = &rest[3..] } else if rest.starts_with("x00") { text.push('\0'); rest = &rest[3..] }
                else { text.push('%'); if let Some(r) = rest.strip_prefix('%') { rest = r } }
            }
            text.push_str(rest);
            say!(self, "{text}");
            return Ok(());
        }
        let refs = self.decorations(repo, c.id());
        say!(self, "commit {id}{}", if refs.is_empty() { String::new() } else { format!(" ({refs})") });
        if c.parent_count() > 1 { say!(self, "Merge: {}", c.parent_ids().map(|p| p.to_string()[..7].to_string()).collect::<Vec<_>>().join(" ")) }
        say!(self, "Author: {name} <{mail}>\nDate:   {}\n", date(&a.when()));
        for l in String::from_utf8_lossy(c.message_bytes()).trim_end().lines() { say!(self, "    {l}") }
        Ok(())
    }

    /// Git shows these only on a terminal, or when asked.
    fn decorations(&self, repo: &Repository, id: git2::Oid) -> String {
        if !self.has(&["--decorate"]) { return String::new() }
        self.names(repo, id)
    }
    fn names(&self, repo: &Repository, id: git2::Oid) -> String {
        let (head, detached) = ops::head_name(repo);
        let mut names = Vec::new();
        for r in repo.references().into_iter().flatten().flatten() {
            if r.kind() != Some(git2::ReferenceType::Direct) || r.peel_to_commit().map(|c| c.id()).ok() != Some(id) { continue }
            let short = r.shorthand().unwrap_or("").to_string();
            if r.is_tag() { names.push(format!("tag: {short}")) } else if r.is_branch() && short == head && !detached { names.insert(0, format!("HEAD -> {short}")) } else if r.is_branch() || r.is_remote() { names.push(short) }
        }
        names.join(", ")
    }

    fn branch(&mut self, args: &[String]) -> Result<i32> {
        self.split(args, &["--format", "-u", "--set-upstream-to"], &["-a", "--all", "-r", "--remotes", "-d", "-D", "--delete", "-m", "-M", "--show-current", "-v", "-vv", "--list", "-l", "-q", "--no-color"])?;
        let repo = self.repo()?;
        if self.has(&["--show-current"]) { let (n, detached) = ops::head_name(&repo); if !detached { say!(self, "{n}") } return Ok(0) }
        if self.has(&["-d", "-D", "--delete"]) {
            for n in self.values.clone() {
                let mut b = repo.find_branch(&n, BranchType::Local).map_err(|_| format!("branch '{n}' not found."))?;
                let id = b.get().target().ok_or("bad branch")?;
                let merged = repo.head().ok().and_then(|h| h.target()).is_some_and(|h| h == id || repo.graph_descendant_of(h, id).unwrap_or(false));
                if !merged && !self.has(&["-D"]) { return Err(format!("the branch '{n}' is not fully merged. If you are sure you want to delete it, run 'git branch -D {n}'")) }
                b.delete().map_err(e)?;
                say!(self, "Deleted branch {n} (was {}).", &id.to_string()[..7]);
            }
            return Ok(0);
        }
        if self.has(&["-m", "-M"]) {
            let (old, new) = match self.values.as_slice() { [n] => (ops::head_name(&repo).0, n.clone()), [a, b] => (a.clone(), b.clone()), _ => return Err("branch name required".into()) };
            if repo.head().is_err() { repo.set_head(&format!("refs/heads/{new}")).map_err(e)? } else { repo.find_branch(&old, BranchType::Local).and_then(|mut b| b.rename(&new, self.has(&["-M"])).map(|_| ())).map_err(e)? }
            return Ok(0);
        }
        if let Some(up) = self.value(&["-u", "--set-upstream-to"]) {
            let name = self.values.first().cloned().unwrap_or(ops::head_name(&repo).0);
            repo.find_branch(&name, BranchType::Local).and_then(|mut b| b.set_upstream(Some(&up))).map_err(e)?;
            return Ok(0);
        }
        if let (Some(name), false) = (self.values.first().cloned(), self.has(&["--list", "-l"])) {
            let start = repo.revparse_single(self.values.get(1).map(String::as_str).unwrap_or("HEAD")).and_then(|o| o.peel_to_commit()).map_err(e)?;
            repo.branch(&name, &start, false).map_err(e)?;
            return Ok(0);
        }
        let mut lines = Vec::new();
        for (b, kind) in repo.branches(None).map_err(e)?.flatten() {
            let remote = kind == BranchType::Remote;
            if remote && !self.has(&["-a", "--all", "-r", "--remotes"]) || !remote && self.has(&["-r", "--remotes"]) { continue }
            let name = b.name().unwrap_or("").to_string();
            if self.value(&["--format"]).is_some() { lines.push((remote, name)); continue }
            let shown = if remote && self.has(&["-a", "--all"]) { format!("remotes/{name}") } else { name };
            let more = if self.has(&["-v", "-vv"]) { b.get().peel_to_commit().map(|c| format!(" {} {}", &c.id().to_string()[..7], c.summary().ok().flatten().unwrap_or(""))).unwrap_or_default() } else { String::new() };
            lines.push((remote, format!("{} {shown}{more}", if b.is_head() { "*" } else { " " })));
        }
        lines.sort_by(|a, b| (a.0, a.1[a.1.len().min(2)..].to_string()).cmp(&(b.0, b.1[b.1.len().min(2)..].to_string())));
        for (_, l) in lines { say!(self, "{l}") }
        Ok(0)
    }

    fn rev_parse(&mut self, args: &[String]) -> Result<i32> {
        let repo = self.repo()?;
        let root = self.root(&repo);
        let (mut abbreviated, mut short, mut quiet) = (false, false, false);
        for a in args {
            match a.as_str() {
                "--show-toplevel" => { let r = root.clone()?; say!(self, "{}", r.display()) }
                "--git-dir" | "--absolute-git-dir" => { let p = repo.path(); let shown = if a == "--git-dir" && root.as_ref().is_ok_and(|r| std::fs::canonicalize(&self.folder).ok().as_ref() == Some(r)) { ".git".to_string() } else { p.display().to_string().trim_end_matches('/').to_string() }; say!(self, "{shown}") }
                "--is-inside-work-tree" => say!(self, "{}", root.is_ok()),
                "--is-inside-git-dir" | "--is-bare-repository" => say!(self, "false"),
                "--show-prefix" => { let p = self.relative(&repo, ".")?; say!(self, "{}", if p.is_empty() { p } else { p + "/" }) }
                "--abbrev-ref" => abbreviated = true,
                "--short" => short = true,
                "--verify" => {}
                "-q" | "--quiet" => quiet = true,
                option if option.starts_with('-') => return Err(format!("option {option} is not supported by the git in CodexDEV")),
                revision => {
                    if abbreviated {
                        if revision == "HEAD" { let (n, detached) = ops::head_name(&repo); say!(self, "{}", if detached { "HEAD".into() } else { n }) }
                        else { let n = repo.revparse_ext(revision).ok().and_then(|x| x.1.and_then(|r| r.shorthand().ok().map(String::from))).ok_or(format!("ambiguous argument '{revision}'"))?; say!(self, "{n}") }
                    } else {
                        let id = match repo.revparse_single(revision) { Ok(o) => o.id().to_string(), Err(_) if quiet => return Ok(1), Err(_) => return Err(format!("ambiguous argument '{revision}': unknown revision or path not in the working tree.")) };
                        say!(self, "{}", if short { &id[..7] } else { &id })
                    }
                }
            }
        }
        Ok(0)
    }
}


/// The root itself, "", is not a file; libgit2 does not accept it as a path.
fn tracked(index: &git2::Index, path: &str) -> bool { !path.is_empty() && index.get_path(Path::new(path), 0).is_some() }

/// Names with special characters in quotes, as Git writes them; the status format also quotes spaces.
fn quoted(name: &str, spaces: bool) -> String {
    if !name.chars().any(|c| c.is_control() || matches!(c, '"' | '\\') || spaces && c == ' ') { return name.to_string() }
    let inner: String = name.chars().map(|c| match c { '"' => "\\\"".into(), '\\' => "\\\\".into(), '\n' => "\\n".into(), '\t' => "\\t".into(), c if c.is_control() => format!("\\{:03o}", c as u32), c => c.to_string() }).collect();
    format!("\"{inner}\"")
}

// MARK: Dates, without a time library

fn civil(t: &git2::Time) -> (i64, u32, u32, u32, u32, u32, usize) {
    let local = t.seconds() + t.offset_minutes() as i64 * 60;
    let (days, s) = (local.div_euclid(86400), local.rem_euclid(86400) as u32);
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let (d, m) = ((doy - (153 * mp + 2) / 5 + 1) as u32, if mp < 10 { mp + 3 } else { mp - 9 } as u32);
    (yoe + era * 400 + (m <= 2) as i64, m, d, s / 3600, s / 60 % 60, s % 60, (days + 4).rem_euclid(7) as usize)
}
fn zone(t: &git2::Time) -> (char, i32) { (if t.offset_minutes() < 0 { '-' } else { '+' }, t.offset_minutes().abs()) }
fn date(t: &git2::Time) -> String {
    let (y, m, d, h, min, s, w) = civil(t);
    let (sign, o) = zone(t);
    format!("{} {} {d} {h:02}:{min:02}:{s:02} {y} {sign}{:02}{:02}", ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][w], ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][m as usize - 1], o / 60, o % 60)
}
fn iso(t: &git2::Time) -> String {
    let (y, m, d, h, min, s, _) = civil(t);
    let (sign, o) = zone(t);
    if o == 0 { format!("{y}-{m:02}-{d:02}T{h:02}:{min:02}:{s:02}Z") } else { format!("{y}-{m:02}-{d:02}T{h:02}:{min:02}:{s:02}{sign}{:02}:{:02}", o / 60, o % 60) }
}
fn ago(t: &git2::Time) -> String {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    let s = (now - t.seconds()).max(0);
    let (n, unit) = if s < 90 { (s, "second") } else if s < 5400 { (s / 60, "minute") } else if s < 129600 { (s / 3600, "hour") } else if s < 1209600 { (s / 86400, "day") } else if s < 5184000 { (s / 604800, "week") } else if s < 31536000 { (s / 2592000, "month") } else { (s / 31536000, "year") };
    format!("{n} {unit}{} ago", if n == 1 { "" } else { "s" })
}
