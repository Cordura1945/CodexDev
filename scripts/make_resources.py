#!/usr/bin/env python3
"""Writes the shell's command list, its placeholder files and the certificate bundle to build/resources."""
import hashlib, pathlib, plistlib, urllib.request

root = pathlib.Path(__file__).resolve().parent.parent
out = root / "build/resources"
# framework: {function: names}. The names are what a person or Codex types.
COMMANDS = {
    "text": {"cat_main": "cat", "diff_main": "diff", "ed_main": "ed", "grep_main": "grep egrep fgrep", "head_main": "head", "md5_main": "md5 sha1 sha256",
             "sed_main": "sed", "sort_main": "sort", "tail_main": "tail", "uniq_main": "uniq", "wc_main": "wc"},
    "files": {"base64_main": "base64", "chflags_main": "chflags", "chksum_main": "cksum sum", "chmod_main": "chmod", "compress_main": "compress uncompress",
              "cp_main": "cp", "df_main": "df", "du_main": "du", "gzip_main": "gzip gunzip", "less_main": "less more", "ln_main": "ln link", "ls_main": "ls",
              "mkdir_main": "mkdir", "mv_main": "mv", "rm_main": "rm unlink", "rmdir_main": "rmdir", "stat_main": "stat readlink", "touch_main": "touch"},
    "shell": {"basename_main": "basename", "date_main": "date", "dirname_main": "dirname", "echo_main": "echo", "env_main": "env", "export_main": "export",
              "find_main": "find", "id_main": "id whoami", "printenv_main": "printenv", "pwd_main": "pwd", "realpath_main": "realpath", "setenv_main": "setenv",
              "sleep_main": "sleep", "stty_main": "stty", "tee_main": "tee", "uname_main": "uname", "unsetenv_main": "unsetenv", "w_main": "uptime", "xargs_main": "xargs"},
    "awk": {"awk_main": "awk"}, "tar": {"tar_main": "tar"}, "dash": {"main": "dash"}, "rg": {"rg_ios_main": "rg"},
    "CodexCore": {"codexdev_curl_main": "curl", "codexdev_node_main": "node", "codexdev_bash_main": "bash zsh", "codexdev_tr_main": "tr",
                  "codexdev_text_main": "cut seq nl paste mktemp tac cmp comm sha256sum shasum which tree"},
    "GitCore": {"codexdev_git_main": "git"},
    "SELF": {"cd_main": "cd chdir", "sh_main": "sh", "alias_main": "alias", "unalias_main": "unalias"},
}
commands = {}
for framework, functions in COMMANDS.items():
    for function, names in functions.items():
        library = framework if framework == "SELF" else f"{framework}.framework/{framework}"
        for name in names.split():
            commands[name] = [library, function, "efIimnsxvVECabu" if name == "dash" else "", "no" if name == "dash" else "file"]
bin_folder = out / "bin"
bin_folder.mkdir(parents=True, exist_ok=True)
for old in bin_folder.iterdir():
    if old.name not in commands:
        old.unlink()
with open(out / "commandDictionary.plist", "wb") as f:
    plistlib.dump(commands, f)
for name in commands:
    (bin_folder / name).touch()

# Mozilla's root certificates (MPL-2.0), from a pinned release of the certifi package.
target = out / "cacert.pem"
URL = "https://raw.githubusercontent.com/certifi/python-certifi/2026.11.20/certifi/cacert.pem"
SHA256 = "bb92c6ac31c92f4f553bffd6bf093db02c858c23e111b0b4df9bafa3fdbe00d1"
if not target.exists() or hashlib.sha256(target.read_bytes()).hexdigest() != SHA256:
    data = urllib.request.urlopen(URL, timeout=60).read()
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise SystemExit("cacert.pem: wrong checksum")
    target.write_bytes(data)
print(len(commands), "commands")
