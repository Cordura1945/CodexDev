//! What the app's Git view does, one function per button. Messages are for the user and therefore German.
use git2::build::{CheckoutBuilder, RepoBuilder};
use git2::{BranchType, Diff, DiffFormat, DiffOptions, IndexAddOption, ObjectType, Oid, PushOptions, RemoteCallbacks, Repository, Status, StatusOptions};
use serde_json::{json, Value};
use crate::http;
use std::path::Path;

pub(crate) type Result<T> = std::result::Result<T, String>;
pub(crate) fn text(e: git2::Error) -> String { e.message().to_string() }

pub(crate) fn open(folder: &Path) -> Result<Repository> {
    // Only up to the projects' parent: a repository around everything is never meant.
    Repository::discover(folder).map_err(|_| "Dieser Ordner ist kein Git-Repository.".to_string())
}

pub fn call(folder: &Path, request: &Value) -> Result<Value> {
    let arg = |k: &str| request[k].as_str().unwrap_or("").to_string();
    let paths = || -> Vec<String> { request["paths"].as_array().map(|a| a.iter().filter_map(|v| v.as_str().map(String::from)).collect()).unwrap_or_default() };
    let op = arg("op");
    match op.as_str() {
        "init" => { init(folder)?; return Ok(json!(true)) }
        "clone" => { clone(&arg("url"), folder, false)?; return Ok(json!(true)) }
        "identity" => return identity(request["name"].as_str(), request["email"].as_str()),
        _ => {}
    }
    let repo = open(folder)?;
    match op.as_str() {
        "status" => status(&repo),
        "diff" => Ok(json!(diff_text(&repo, request["staged"].as_bool().unwrap_or(false), &paths())?)),
        "stage" => { stage(&repo, &paths())?; Ok(json!(true)) }
        "unstage" => { unstage(&repo, &paths())?; Ok(json!(true)) }
        "discard" => { discard(&repo, &paths())?; Ok(json!(true)) }
        "commit" => Ok(json!(commit(&repo, &arg("message"), request["amend"].as_bool().unwrap_or(false))?.to_string())),
        "log" => log(&repo, request["limit"].as_u64().unwrap_or(100) as usize),
        "show" => Ok(json!(show_diff(&repo, &arg("id"))?)),
        "branches" => branches(&repo),
        "checkout" => { checkout(&repo, &arg("name"), request["create"].as_bool().unwrap_or(false), false)?; Ok(json!(true)) }
        "delete_branch" => { repo.find_branch(&arg("name"), BranchType::Local).and_then(|mut b| b.delete()).map_err(text)?; Ok(json!(true)) }
        "remote" => { set_remote(&repo, "origin", &arg("url"))?; Ok(json!(true)) }
        "fetch" => { fetch(&repo, "origin", false)?; Ok(json!(true)) }
        "pull" => Ok(json!(pull(&repo, false)?)),
        "push" => { push(&repo, None, None, false, true, false)?; Ok(json!(true)) }
        _ => Err(format!("Unbekannte Git-Aktion: {op}")),
    }
}

pub(crate) fn init(folder: &Path) -> Result<Repository> {
    let mut options = git2::RepositoryInitOptions::new();
    let branch = git2::Config::open_default().and_then(|c| c.get_string("init.defaultBranch")).unwrap_or("main".into());
    { options.initial_head(&branch).map_err(text)?; Repository::init_opts(folder, &options) }.map_err(text)
}

// MARK: Status

pub(crate) fn letter(s: Status, staged: bool) -> char {
    let of = |new, modified, renamed, deleted, kind| if s.contains(new) { 'A' } else if s.contains(modified) { 'M' } else if s.contains(renamed) { 'R' } else if s.contains(deleted) { 'D' } else if s.contains(kind) { 'T' } else { ' ' };
    if staged { of(Status::INDEX_NEW, Status::INDEX_MODIFIED, Status::INDEX_RENAMED, Status::INDEX_DELETED, Status::INDEX_TYPECHANGE) }
    else if s.contains(Status::WT_NEW) { '?' }
    else { of(Status::empty() | Status::IGNORED, Status::WT_MODIFIED, Status::WT_RENAMED, Status::WT_DELETED, Status::WT_TYPECHANGE) }
}

pub(crate) struct Entry { pub path: String, pub from: Option<String>, pub staged: char, pub unstaged: char, pub conflict: bool }

pub(crate) fn entries(repo: &Repository, all_files: bool) -> Result<Vec<Entry>> {
    let mut options = StatusOptions::new();
    options.include_untracked(true).recurse_untracked_dirs(all_files).renames_head_to_index(true).exclude_submodules(true);
    let statuses = repo.statuses(Some(&mut options)).map_err(text)?;
    Ok(statuses.iter().filter(|e| !e.status().contains(Status::IGNORED)).map(|e| Entry {
        path: String::from_utf8_lossy(e.head_to_index().or(e.index_to_workdir()).and_then(|d| d.new_file().path_bytes().map(|p| p.to_vec())).unwrap_or(e.path_bytes().to_vec()).as_slice()).into_owned(),
        from: e.head_to_index().filter(|_| e.status().contains(Status::INDEX_RENAMED)).and_then(|d| d.old_file().path().map(|p| p.to_string_lossy().into_owned())),
        staged: letter(e.status(), true), unstaged: letter(e.status(), false), conflict: e.status().contains(Status::CONFLICTED),
    }).collect())
}

pub(crate) fn head_name(repo: &Repository) -> (String, bool) {
    match repo.head() {
        Ok(h) if h.is_branch() => (h.shorthand().unwrap_or("?").into(), false),
        Ok(h) => (h.target().map(|t| t.to_string()[..7].to_string()).unwrap_or_default(), true),
        // Before the first commit HEAD points at a branch that does not exist yet.
        Err(_) => (repo.find_reference("HEAD").ok().and_then(|r| r.symbolic_target().ok().flatten().map(|t| t.trim_start_matches("refs/heads/").to_string())).unwrap_or("main".into()), false),
    }
}

pub(crate) fn upstream(repo: &Repository) -> Option<(String, usize, usize)> {
    let head = repo.head().ok()?;
    let branch = repo.find_branch(head.shorthand().ok()?, BranchType::Local).ok()?;
    let up = branch.upstream().ok()?;
    let (ahead, behind) = repo.graph_ahead_behind(head.target()?, up.get().target()?).ok()?;
    let name = up.name().ok()?.to_string();
    Some((name, ahead, behind))
}

fn status(repo: &Repository) -> Result<Value> {
    let (branch, detached) = head_name(repo);
    let up = upstream(repo);
    let stats = |staged| -> Result<Value> {
        let s = diff(repo, staged, &[])?.stats().map_err(text)?;
        Ok(json!([s.insertions(), s.deletions()]))
    };
    Ok(json!({
        "branch": branch, "detached": detached, "root": repo.workdir().map(|p| p.to_string_lossy()),
        "upstream": up.as_ref().map(|u| &u.0), "ahead": up.as_ref().map(|u| u.1), "behind": up.as_ref().map(|u| u.2),
        "remote": repo.find_remote("origin").ok().and_then(|r| r.url().ok().map(without_password)),
        "merging": repo.state() != git2::RepositoryState::Clean, "empty": repo.head().is_err(),
        "stagedLines": stats(true)?, "unstagedLines": stats(false)?,
        "files": entries(repo, true)?.iter().map(|e| json!({"path": e.path, "from": e.from, "staged": e.staged.to_string().trim(), "unstaged": e.unstaged.to_string().trim(), "conflict": e.conflict})).collect::<Vec<_>>(),
    }))
}

pub(crate) fn without_password(url: &str) -> String {
    match (url.split_once("://"), url.find('@')) {
        (Some((scheme, rest)), Some(_)) if rest.split('/').next().unwrap_or("").contains('@') => format!("{scheme}://{}", rest.split_once('@').map(|x| x.1).unwrap_or(rest)),
        _ => url.to_string(),
    }
}

// MARK: Differences

pub(crate) fn diff<'r>(repo: &'r Repository, staged: bool, paths: &[String]) -> Result<Diff<'r>> {
    let mut options = DiffOptions::new();
    options.disable_pathspec_match(true);
    for p in paths { options.pathspec(p).map_err(text)?; }
    if staged {
        let tree = repo.head().ok().and_then(|h| h.peel_to_tree().ok());
        repo.diff_tree_to_index(tree.as_ref(), None, Some(&mut options)).map_err(text)
    } else {
        options.include_untracked(!paths.is_empty()).show_untracked_content(!paths.is_empty()).recurse_untracked_dirs(true);
        repo.diff_index_to_workdir(None, Some(&mut options)).map_err(text)
    }
}

pub(crate) fn patch(diff: &Diff) -> Result<Vec<u8>> {
    let mut out = Vec::new();
    diff.print(DiffFormat::Patch, |_, _, line| {
        if matches!(line.origin(), '+' | '-' | ' ') { out.push(line.origin() as u8) }
        out.extend_from_slice(line.content());
        true
    }).map_err(text)?;
    Ok(out)
}

fn diff_text(repo: &Repository, staged: bool, paths: &[String]) -> Result<String> {
    Ok(String::from_utf8_lossy(&patch(&diff(repo, staged, paths)?)?).into_owned())
}

pub(crate) fn commit_diff<'r>(repo: &'r Repository, commit: &git2::Commit<'r>) -> Result<Diff<'r>> {
    let tree = commit.tree().map_err(text)?;
    let parent = commit.parent(0).ok().and_then(|p| p.tree().ok());
    let mut diff = repo.diff_tree_to_tree(parent.as_ref(), Some(&tree), None).map_err(text)?;
    diff.find_similar(None).map_err(text)?;
    Ok(diff)
}

fn show_diff(repo: &Repository, id: &str) -> Result<String> {
    let commit = repo.revparse_single(id).and_then(|o| o.peel_to_commit()).map_err(text)?;
    Ok(String::from_utf8_lossy(&patch(&commit_diff(repo, &commit)?)?).into_owned())
}

// MARK: Index and commits

pub(crate) fn stage(repo: &Repository, paths: &[String]) -> Result<()> {
    let mut index = repo.index().map_err(text)?;
    let root = repo.workdir().ok_or("Dieses Repository hat keine Arbeitskopie.")?;
    if paths.is_empty() {
        index.add_all(["*"], IndexAddOption::DEFAULT, None).map_err(text)?;
        index.update_all(["*"], None).map_err(text)?;
    }
    for p in paths {
        let path = Path::new(p);
        if root.join(p).symlink_metadata().is_ok() { index.add_path(path) } else { index.remove_path(path) }.map_err(text)?;
    }
    index.write().map_err(text)
}

pub(crate) fn unstage(repo: &Repository, paths: &[String]) -> Result<()> {
    match repo.head().ok().and_then(|h| h.peel(ObjectType::Commit).ok()) {
        Some(head) if paths.is_empty() => repo.reset_default(Some(&head), ["*"]).map_err(text),
        Some(head) => repo.reset_default(Some(&head), paths).map_err(text),
        None => {
            let mut index = repo.index().map_err(text)?;
            if paths.is_empty() { index.clear().map_err(text)? }
            for p in paths { index.remove_path(Path::new(p)).map_err(text)? }
            index.write().map_err(text)
        }
    }
}

/// Puts files back to what the index holds; new files are deleted. The app asks the user first.
pub(crate) fn discard(repo: &Repository, paths: &[String]) -> Result<()> {
    if paths.is_empty() { return Err("Keine Dateien ausgewählt.".into()) }
    // Only paths inside this project.
    if let Some(p) = paths.iter().find(|p| p.is_empty() || Path::new(p).components().any(|c| !matches!(c, std::path::Component::Normal(_)))) { return Err(format!("Ungültiger Pfad: {p}")) }
    let index = repo.index().map_err(text)?;
    let root = repo.workdir().ok_or("Dieses Repository hat keine Arbeitskopie.")?;
    let (known, new): (Vec<_>, Vec<_>) = paths.iter().partition(|p| index.get_path(Path::new(p), 0).is_some());
    if !known.is_empty() {
        let mut options = CheckoutBuilder::new();
        options.force().disable_pathspec_match(true);
        for p in &known { options.path(p.as_str()).map_err(text)?; }
        repo.checkout_index(None, Some(&mut options)).map_err(text)?;
    }
    for p in new {
        std::fs::remove_file(root.join(p)).map_err(|e| format!("{p}: {e}"))?;
    }
    Ok(())
}

pub(crate) fn signature(repo: &Repository) -> Result<git2::Signature<'static>> {
    repo.signature().map(|s| s.to_owned()).map_err(|_| "Es fehlen Name und E-Mail für Commits. Trage beides in den Einstellungen unter Git ein (git config user.name / user.email).".into())
}

pub(crate) fn commit(repo: &Repository, message: &str, amend: bool) -> Result<Oid> {
    if message.trim().is_empty() && !amend { return Err("Der Commit braucht eine Nachricht.".into()) }
    let mut index = repo.index().map_err(text)?;
    if index.has_conflicts() { return Err("Es gibt noch Konflikte. Löse sie und merke die Dateien vor.".into()) }
    let tree = repo.find_tree(index.write_tree().map_err(text)?).map_err(text)?;
    let who = signature(repo)?;
    let head = repo.head().ok().and_then(|h| h.peel_to_commit().ok());
    let message = if message.ends_with('\n') || message.is_empty() { message.to_string() } else { format!("{message}\n") };
    if amend {
        let old = head.ok_or("Es gibt noch keinen Commit.")?;
        return old.amend(Some("HEAD"), None, Some(&who), None, if message.is_empty() { None } else { Some(&message) }, Some(&tree)).map_err(text);
    }
    let mut parents: Vec<git2::Commit> = head.into_iter().collect();
    if let Ok(other) = repo.find_reference("MERGE_HEAD").and_then(|r| r.peel_to_commit()) { parents.push(other) }
    if parents.len() == 1 && parents[0].tree_id() == tree.id() { return Err("Es ist nichts zum Commit vorgemerkt.".into()) }
    let id = repo.commit(Some("HEAD"), &who, &who, &message, &tree, &parents.iter().collect::<Vec<_>>()).map_err(text)?;
    repo.cleanup_state().map_err(text)?;
    Ok(id)
}

fn log(repo: &Repository, limit: usize) -> Result<Value> {
    if repo.head().is_err() { return Ok(json!([])) }
    let mut walk = repo.revwalk().map_err(text)?;
    walk.set_sorting(git2::Sort::TIME | git2::Sort::TOPOLOGICAL).map_err(text)?;
    walk.push_head().map_err(text)?;
    Ok(walk.take(limit).filter_map(|id| repo.find_commit(id.ok()?).ok()).map(|c| json!({
        "id": c.id().to_string(), "summary": c.summary().ok().flatten().unwrap_or(""), "body": c.body().ok().flatten().unwrap_or(""),
        "author": String::from_utf8_lossy(c.author().name_bytes()), "time": c.time().seconds(),
    })).collect())
}

// MARK: Branches

fn branches(repo: &Repository) -> Result<Value> {
    let mut all = Vec::new();
    for b in repo.branches(None).map_err(text)?.flatten() {
        if b.0.get().kind() == Some(git2::ReferenceType::Symbolic) { continue }
        all.push(json!({"name": b.0.name().unwrap_or(""), "remote": b.1 == BranchType::Remote, "current": b.0.is_head()}));
    }
    Ok(json!(all))
}

pub(crate) fn checkout(repo: &Repository, name: &str, create: bool, force: bool) -> Result<()> {
    if name.is_empty() { return Err("Der Branch braucht einen Namen.".into()) }
    if create {
        match repo.head() {
            Ok(head) => { repo.branch(name, &head.peel_to_commit().map_err(text)?, false).map_err(text)?; }
            // Nothing committed yet: only the name changes.
            Err(_) => return repo.set_head(&format!("refs/heads/{name}")).map_err(text),
        }
    } else if repo.find_branch(name, BranchType::Local).is_err() {
        // A branch of the remote gets a local one that follows it.
        let remote = if name.contains('/') { name.to_string() } else { format!("origin/{name}") };
        if let Ok(found) = repo.find_branch(&remote, BranchType::Remote) {
            let short = remote.split_once('/').map(|x| x.1).unwrap_or(name).to_string();
            if repo.find_branch(&short, BranchType::Local).is_err() {
                let mut local = repo.branch(&short, &found.get().peel_to_commit().map_err(text)?, false).map_err(text)?;
                local.set_upstream(Some(&remote)).map_err(text)?;
            }
            return checkout(repo, &short, false, force);
        }
    }
    let mut options = CheckoutBuilder::new();
    if force { options.force(); } else { options.safe(); }
    let conflict = |e: git2::Error| if e.code() == git2::ErrorCode::Conflict { "Nicht gespeicherte Änderungen würden überschrieben. Erst committen oder verwerfen.".to_string() } else { text(e) };
    if repo.find_branch(name, BranchType::Local).is_ok() {
        let target = repo.revparse_single(&format!("refs/heads/{name}")).map_err(text)?;
        repo.checkout_tree(&target, Some(&mut options)).map_err(conflict)?;
        repo.set_head(&format!("refs/heads/{name}")).map_err(text)
    } else {
        let target = repo.revparse_single(name).and_then(|o| o.peel(ObjectType::Commit)).map_err(|_| format!("Branch oder Commit nicht gefunden: {name}"))?;
        repo.checkout_tree(&target, Some(&mut options)).map_err(conflict)?;
        repo.set_head_detached(target.id()).map_err(text)
    }
}

// MARK: Remotes

fn explain<T>(result: std::result::Result<T, git2::Error>) -> Result<T> {
    match (result, http::failure()) {
        (_, Some(why)) => Err(why),
        (Ok(v), None) => Ok(v),
        (Err(e), None) if e.code() == git2::ErrorCode::NotFastForward => Err("Der Server hat neuere Commits (non-fast-forward). Erst holen und zusammenführen.".into()),
        (Err(e), None) => Err(text(e)),
    }
}

fn check_url(url: &str) -> Result<()> {
    let local = cfg!(not(target_vendor = "apple")) || url.starts_with("http://127.0.0.1");
    if url.starts_with("https://") || local { return Ok(()) }
    Err("Nur https-Adressen werden unterstützt, zum Beispiel https://github.com/name/projekt (SSH is not available).".into())
}

pub(crate) fn clone(url: &str, folder: &Path, command: bool) -> Result<Repository> {
    check_url(url)?;
    http::begin(command);
    explain(RepoBuilder::new().clone(url, folder))
}

pub(crate) fn set_remote(repo: &Repository, name: &str, url: &str) -> Result<()> {
    check_url(url)?;
    if repo.find_remote(name).is_ok() { repo.remote_set_url(name, url).map_err(text) } else { repo.remote(name, url).map(|_| ()).map_err(text) }
}

pub(crate) fn fetch(repo: &Repository, name: &str, command: bool) -> Result<()> {
    let mut remote = repo.find_remote(name).map_err(|_| format!("Es ist kein Server „{name}“ eingerichtet."))?;
    check_url(remote.url().map_err(text)?)?;
    http::begin(command);
    explain(remote.fetch(&[] as &[&str], None, None))
}

/// Fetches and brings the branch up to date. Returns what happened: current, fast-forward, merged or conflicts.
pub(crate) fn pull(repo: &Repository, command: bool) -> Result<String> {
    fetch(repo, "origin", command)?;
    let (branch, detached) = head_name(repo);
    if detached { return Err("Kein Branch ausgecheckt (detached HEAD).".into()) }
    let up = repo.find_branch(&branch, BranchType::Local).ok().and_then(|b| b.upstream().ok())
        .or_else(|| repo.find_branch(&format!("origin/{branch}"), BranchType::Remote).ok())
        .ok_or(format!("Der Branch „{branch}“ hat kein Gegenstück auf dem Server."))?;
    let id = up.get().peel_to_commit().map_err(text)?.id();
    let name = up.name().unwrap_or("origin").to_string();
    merge(repo, id, &name)
}

pub(crate) fn merge(repo: &Repository, id: Oid, name: &str) -> Result<String> {
    let (branch, _) = head_name(repo);
    let reference = format!("refs/heads/{branch}");
    let theirs = repo.find_annotated_commit(id).map_err(text)?;
    let blocked = |e: git2::Error| if e.code() == git2::ErrorCode::Conflict { "Nicht gespeicherte Änderungen würden überschrieben. Erst committen oder verwerfen.".to_string() } else { text(e) };
    if repo.head().is_err() {
        repo.checkout_tree(&repo.find_object(id, None).map_err(text)?, Some(CheckoutBuilder::new().safe())).map_err(blocked)?;
        repo.reference(&reference, id, false, "pull").map_err(text)?;
        return Ok("fast-forward".into());
    }
    let (analysis, _) = repo.merge_analysis(&[&theirs]).map_err(text)?;
    if analysis.is_up_to_date() { return Ok("current".into()) }
    if analysis.is_fast_forward() {
        repo.checkout_tree(&repo.find_object(id, None).map_err(text)?, Some(CheckoutBuilder::new().safe())).map_err(blocked)?;
        repo.reference(&reference, id, true, "merge: Fast-forward").map_err(text)?;
        return Ok("fast-forward".into());
    }
    signature(repo)?;
    repo.merge(&[&theirs], None, Some(CheckoutBuilder::new().safe().allow_conflicts(true).conflict_style_merge(true))).map_err(blocked)?;
    if repo.index().map_err(text)?.has_conflicts() { return Ok("conflicts".into()) }
    commit(repo, &format!("Merge {name}"), false)?;
    Ok("merged".into())
}

pub(crate) fn push(repo: &Repository, remote: Option<&str>, spec: Option<&str>, force: bool, track: bool, command: bool) -> Result<String> {
    let name = remote.unwrap_or("origin");
    let mut remote = repo.find_remote(name).map_err(|_| format!("Es ist kein Server „{name}“ eingerichtet."))?;
    check_url(remote.url().map_err(text)?)?;
    let (branch, detached) = head_name(repo);
    let spec = match spec {
        Some(s) => s.to_string(),
        None if detached => return Err("Kein Branch ausgecheckt (detached HEAD).".into()),
        None => branch.clone(),
    };
    let (from, to) = spec.split_once(':').unwrap_or((&spec, &spec));
    let full = |s: &str, target: bool| if s.is_empty() || s.starts_with("refs/") { s.to_string() } else if s == "HEAD" { format!("refs/heads/{branch}") }
        else if !target && repo.find_reference(&format!("refs/tags/{s}")).is_ok() || target && repo.find_reference(&format!("refs/tags/{from}")).is_ok() { format!("refs/tags/{s}") } else { format!("refs/heads/{s}") };
    http::begin(command);
    let mut callbacks = RemoteCallbacks::new();
    callbacks.push_update_reference(|name, refused| refused.map_or(Ok(()), |why| Err(git2::Error::from_str(&http::fail(format!("{name}: {why}"))))));
    let mut options = PushOptions::new();
    options.remote_callbacks(callbacks);
    let refspec = format!("{}{}:{}", if force { "+" } else { "" }, full(from, false), full(to, true));
    let result = remote.push(&[&refspec], Some(&mut options));
    explain(result)?;
    if track { if let Ok(mut b) = repo.find_branch(from, BranchType::Local) { let _ = b.set_upstream(Some(&format!("{name}/{to}"))); } }
    Ok(format!("{from} -> {to}"))
}

/// Reads, and when both are given sets, who commits.
fn identity(name: Option<&str>, email: Option<&str>) -> Result<Value> {
    if let (Some(name), Some(email)) = (name, email) {
        let mut config = global_config()?;
        config.set_str("user.name", name).and_then(|_| config.set_str("user.email", email)).map_err(text)?;
    }
    let config = git2::Config::open_default().map_err(text)?;
    Ok(json!({"name": config.get_string("user.name").unwrap_or_default(), "email": config.get_string("user.email").unwrap_or_default()}))
}

pub(crate) fn global_config() -> Result<git2::Config> {
    let home = unsafe { git2::opts::get_search_path(git2::ConfigLevel::Global) }.map_err(text)?;
    git2::Config::open(&Path::new(home.to_str().unwrap_or("")).join(".gitconfig")).map_err(text)
}
