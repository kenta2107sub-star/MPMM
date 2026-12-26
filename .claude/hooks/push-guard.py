#!/usr/bin/env python3
"""クラウドのセッションで、claude/ の枝への普通の push だけを通す。

.claude/settings.json の PreToolUse から、クラウド（CLAUDE_CODE_REMOTE が true）のときだけ呼ばれる。
Mac では動かない。止める形を並べると漏れるので、push は通す形だけを決めている。
うっかりを防ぐためのもので、次は止められない: git の別名、ファイルに書いたスクリプトやほかの言語からの実行、
変数の中身、Bash を使わない GitHub の道具。
試験: python3 .claude/hooks/tests/push-guard-test.py
"""
import json
import re
import sys

PUSH_HELP = (
    "クラウドから送れるのは、claude/ で始まる枝だけです。枝の名前を省かずに、次の形で打ってください。\n"
    "  git push -u origin claude/<枝の名前>\n"
    "使えるオプションは -u・-q・-v・--dry-run・--no-verify などで、強制の上書きと枝の削除はできません。\n"
    "main へ入れるときは、本人に、GitHub の画面でのマージか、Mac での反映を頼んでください。"
)
API_HELP = (
    "gh や GitHub の API での、マージ、枝の削除、枝やファイルの直接の書き換えはできません。\n"
    "変更は claude/ の枝へ push し、main へ入れるのは本人に頼んでください。"
)

SHELLS = {"bash", "sh", "zsh", "dash"}
PROGRAMS = SHELLS | {"git", "gh", "curl", "eval"}
# 後ろに書いたコマンドを実行するもの。オプションは読み飛ばし、最初に出てくる PROGRAMS から判断する
LAUNCHERS = {"timeout", "nohup", "sudo", "env", "exec", "nice", "xargs", "time", "stdbuf", "setsid"}
KEYWORDS = {"if", "then", "elif", "else", "do", "while", "until", "!", "{", "}"}
# 後ろの語をただの文字として扱うもの
TEXT_ONLY = {"echo", "printf", "grep", "rg", "command", "which", "type"}
GIT_OPTIONS_WITH_VALUE = {"-C", "-c", "--git-dir", "--work-tree", "--namespace"}
PUSH_OPTIONS = re.compile(
    r"-[uqvn]+|--(?:set-upstream|quiet|verbose|progress|no-progress|porcelain|dry-run|no-verify)"
)
PUSH_TARGET = re.compile(r"(?:[^:+\s][^:\s]*:)?(?:refs/heads/)?claude/[\w./#@-]+")
API_PATH = re.compile(r"(?:https?://api\.github\.com)?/?repos/[^=\s?]*(?:\?\S*)?")
CHANGES_BRANCH = re.compile(
    r"/(?:merges|merge-upstream|git/refs|contents|pulls/[^/]+/merge|branches/.+/rename)(?=[/?]|$)"
)
CHANGES_BRANCH_GRAPHQL = re.compile(
    r"\b(?:mergePullRequest|enablePullRequestAutoMerge|mergeBranch|createCommitOnBranch|(?:create|update|delete)Refs?)\b"
)
PLAIN = re.compile(r"[^\s\\'\"`$#<>&;|()]+")
REDIRECT = re.compile(r"<<<|<<-?|&>>?|[<>]+[&|]?")


class Command:
    def __init__(self, words, line):
        self.words = words
        self.line = line  # | でつながるコマンドは同じ番号


class Shell:
    """シェルの文を先頭から1回だけ読み、実行されるコマンドを、語のリストに分ける。"""

    def __init__(self, text):
        self.text, self.at, self.line = text, 0, 0
        self.commands = []
        self.inputs = []  # (番号, 本文)。ヒアドキュメントと <<< で渡される文
        self.waiting = []  # 本文をまだ読んでいないヒアドキュメント
        self.arithmetic = True
        self.read_list(None)

    def read_list(self, closing):
        """closing（閉じかっこかバッククォート）か、文の終わりまで読む。"""
        text, words, word = self.text, [], None
        skip = None  # 次の語の扱い。redirect は捨て、heredoc は終わりの印、herestring は渡す文として覚える
        quoted = False
        line = self.next_line()

        def end_word():
            nonlocal word, skip, quoted
            if word is None:
                return
            if skip == "heredoc":
                self.waiting.append((line, word, quoted))
            elif skip == "herestring":
                self.inputs.append((line, word))
            elif skip is None:
                words.append(word)
            word, skip, quoted = None, None, False

        def end_command():
            nonlocal words, skip
            end_word()
            skip = None
            if words:
                self.commands.append(Command(words, line))
            words = []

        while self.at < len(text):
            char = text[self.at]
            if char == closing:
                self.at += 1
                break
            plain = PLAIN.match(text, self.at)
            if plain:
                word = (word or "") + plain.group()
                self.at = plain.end()
            elif char == "\\":
                following = text[self.at + 1:self.at + 2]
                if following != "\n":
                    word, quoted = (word or "") + following, True
                self.at += 2
            elif text.startswith("$'", self.at):
                word, quoted = (word or "") + self.read_ansi_quoted(), True
            elif char == "'":
                end = text.find("'", self.at + 1)
                end = len(text) if end < 0 else end
                word, quoted = (word or "") + text[self.at + 1:end], True
                self.at = end + 1
            elif char == '"' or text.startswith('$"', self.at):
                self.at += 1 if char == '"' else 2
                word, quoted = (word or "") + self.read_expanded('"'), True
            elif text.startswith("((", self.at) and word is None and self.skip_arithmetic(2):
                pass
            elif char == "`" or text.startswith("$(", self.at):
                word = (word or "") + self.read_substitution()
            elif char == "#" and word is None:
                end = text.find("\n", self.at)
                self.at = len(text) if end < 0 else end
            elif char in "<>" or text.startswith("&>", self.at):
                if word is not None and word.isdigit():
                    word = None  # 2> の 2
                end_word()
                operator = REDIRECT.match(text, self.at).group()
                self.at += len(operator)
                skip = {"<<": "heredoc", "<<-": "heredoc", "<<<": "herestring"}.get(operator, "redirect")
            elif char in ";&|()\n":
                end_command()
                pipe = char == "|" and text[self.at + 1:self.at + 2] != "|"
                self.at += 2 if text[self.at:self.at + 2] in ("||", "&&", "|&") else 1
                if not pipe:
                    line = self.next_line()
                if char == "(":
                    self.read_list(")")
                elif char == "\n":
                    self.read_heredocs()
            elif char.isspace():
                end_word()
                self.at += 1
            else:  # 語の途中の # と、$名前 の $
                word = (word or "") + char
                self.at += 1
        end_command()

    def next_line(self):
        self.line += 1
        return self.line

    def read_expanded(self, closing):
        """二重引用符の中と、引用符のないヒアドキュメントの本文。$(...) と `...` だけは実行される。"""
        text, parts, start = self.text, [], self.at
        while self.at < len(text) and text[self.at] != closing:
            char = text[self.at]
            if char == "\\":
                following = text[self.at + 1:self.at + 2]
                parts.append(text[start:self.at])
                parts.append("" if following == "\n" else following if following in '$`"\\' else char + following)
                self.at += 2
                start = self.at
            elif char == "`" or text.startswith("$(", self.at):
                parts.append(text[start:self.at])
                parts.append(self.read_substitution())
                start = self.at
            else:
                self.at += 1
        parts.append(text[start:self.at])
        self.at += 1
        return "".join(parts)

    def read_ansi_quoted(self):
        """$'...'。普通の引用符と違い、\\' では閉じない。"""
        found = re.compile(r"\$'((?:[^'\\]|\\.)*)'?", re.DOTALL).match(self.text, self.at)
        self.at = found.end()
        return re.sub(r"\\(.)", lambda m: "\n" if m.group(1) == "n" else m.group(1), found.group(1), flags=re.DOTALL)

    def skip_arithmetic(self, opening):
        """((...)) と $((...)) を読み飛ばす。中の << はヒアドキュメントではない。計算でなければ何もしない。"""
        if not self.arithmetic:
            return False
        depth, at = 2, self.at + opening
        for found in re.compile(r"[()]").finditer(self.text, at):
            depth += 1 if found.group() == "(" else -1
            if depth == 0:
                inside = self.text[at:found.start()]
                if not inside.endswith(")") or re.search(r"\b(?:git|gh|curl)\s", inside):
                    return False
                self.at = found.end()
                return True
        self.arithmetic = False  # 閉じていない。何度も最後まで探さない
        return False

    def read_substitution(self):
        """$(...) と `...` の中もコマンドとして読む。結果の文字は分からないので $ を残す。"""
        if self.text.startswith("$((", self.at) and self.skip_arithmetic(3):
            return "$"
        backquote = self.text[self.at] == "`"
        commands, inputs = len(self.commands), len(self.inputs)
        self.at += 1 if backquote else 2
        self.read_list("`" if backquote else ")")
        # "$(cat <<'EOF' ...)" は、本文がそのまま結果になる
        if [c.words for c in self.commands[commands:]] == [["cat"]] and len(self.inputs) == inputs + 1:
            return self.inputs[inputs][1]
        return "$"

    def read_heredocs(self):
        waiting, self.waiting = self.waiting, []
        for line, mark, quoted in waiting:
            lines = []
            while self.at < len(self.text):
                end = self.text.find("\n", self.at)
                end = len(self.text) if end < 0 else end
                content = self.text[self.at:end]
                self.at = end + 1
                if content.lstrip("\t") == mark:
                    break
                lines.append(content)
            body = "\n".join(lines)
            if not quoted and ("$(" in body or "`" in body):
                inner = Shell("")
                inner.text, inner.at = body, 0
                inner.read_expanded(None)
                self.commands += [Command(c.words, -1) for c in inner.commands]
            self.inputs.append((line, body))


def problem(text, depth=0):
    """断る理由を返す。問題がなければ None。"""
    if depth > 5:
        return PUSH_HELP
    shell = Shell(text)
    scripts = []
    for command in shell.commands:
        words = program_words(command.words)
        if not words:
            continue
        name, args = words[0].rsplit("/", 1)[-1], words[1:]
        reason = None
        if name == "git":
            reason = git_problem(args)
        elif name == "gh":
            reason = gh_problem(args)
        elif name == "curl":
            reason = curl_problem(args)
        elif name == "eval":
            scripts.append(" ".join(args))
        elif name in SHELLS:
            script, reads_input = shell_script(args)
            if script is not None:
                scripts.append(script)
            elif reads_input:  # bash <<EOF、cat <<EOF | bash、echo '...' | bash は、渡した文が実行される
                scripts += [body for line, body in shell.inputs if line == command.line]
                scripts += [
                    " ".join(c.words[1:]) for c in shell.commands
                    if c.line == command.line and c.words[0] in ("echo", "printf")
                ]
        if reason:
            return reason
    for script in scripts:
        reason = problem(script, depth + 1)
        if reason:
            return reason
    return None


def program_words(words):
    """if や FOO=1、timeout 60 などを除き、実際に動くプログラムから始まる語を返す。"""
    while words and (words[0] in KEYWORDS or words[0] == "function" or re.match(r"\w+=", words[0])):
        words = words[2 if words[0] == "function" else 1:]
    if not words:
        return []
    name = words[0].rsplit("/", 1)[-1]
    if name in LAUNCHERS or (name == "command" and words[1:2] not in (["-v"], ["-V"])):
        start = next((i for i, w in enumerate(words) if w.rsplit("/", 1)[-1] in PROGRAMS), None)
        return [] if start is None else words[start:]
    if name not in PROGRAMS | TEXT_ONLY:
        # retry git push ... のように、自作の関数などで包んだ形
        for i in range(1, len(words) - 1):
            if words[i] == "git" and words[i + 1] == "push":
                return words[i:]
    return words


def shell_script(args):
    """bash などの引数から、(-c で渡した文, 標準入力の文を実行するか) を返す。"""
    has_script, at = False, 0
    while at < len(args) and args[at].startswith("-"):
        if re.fullmatch(r"-[a-zA-Z]*c[a-zA-Z]*", args[at]):
            has_script = True
        at += 2 if re.fullmatch(r"-[a-zA-Z]*[oO]", args[at]) else 1
    if has_script:
        return "".join(args[at:at + 1]), False
    return None, at >= len(args) or "-s" in args


def git_problem(args):
    at = 0
    while at < len(args) and args[at].startswith("-"):
        at += 2 if args[at] in GIT_OPTIONS_WITH_VALUE else 1
    action, rest = args[at:at + 1], args[at + 1:]
    if action == ["send-pack"] or (action == ["subtree"] and "push" in rest):
        return PUSH_HELP
    if action != ["push"] or rest in (["--help"], ["-h"]):
        return None
    options = [a for a in rest if a.startswith("-")]
    places = [a for a in rest if not a.startswith("-")]
    fine = (
        all(PUSH_OPTIONS.fullmatch(o) for o in options)
        and len(places) >= 2
        and places[0] == "origin"
        and all(PUSH_TARGET.fullmatch(p) for p in places[1:])
    )
    return None if fine else PUSH_HELP


def gh_problem(args):
    plain, at = [], 0
    while at < len(args) and len(plain) < 2:
        if args[at] in ("-R", "--repo"):
            at += 1
        elif not args[at].startswith("-"):
            plain.append(args[at])
        at += 1
    if plain in (["pr", "merge"], ["repo", "sync"]):
        return API_HELP
    if plain == ["pr", "close"] and {"-d", "--delete-branch"} & set(args):
        return API_HELP
    if plain[:1] != ["api"]:
        return None
    return api_problem(args, method_flags=r"-[a-zA-Z]*X|--method=?", data_flags=r"-[fF]|--field|--raw-field|--input")


def curl_problem(args):
    if not any("api.github.com" in a for a in args):
        return None
    data_flags = r"-[a-zA-Z]*[dFT]|--data|--json|--form|--upload-file"
    if any(re.fullmatch(r"-[a-zA-Z]*G|--get", a) for a in args):
        data_flags = r"(?!)"  # -G では、-d の中身は URL に付くだけで、書き込みにならない
    return api_problem(args, method_flags=r"-[a-zA-Z]*X|--request=?", data_flags=data_flags)


def api_problem(args, method_flags, data_flags):
    if any(re.fullmatch(r"(?:https?://api\.github\.com)?/?graphql", a) for a in args):
        return API_HELP if any(CHANGES_BRANCH_GRAPHQL.search(a) for a in args) else None
    if not any(API_PATH.fullmatch(a) and CHANGES_BRANCH.search(a) for a in args):
        return None
    methods = []
    for i, arg in enumerate(args):
        found = re.match(f"(?:{method_flags})(.*)$", arg)
        if found:
            methods.append(found.group(1) or "".join(args[i + 1:i + 2]))
    if methods:
        return None if all(m.upper() in ("GET", "HEAD") for m in methods) else API_HELP
    return API_HELP if any(re.match(data_flags, a) for a in args) else None


def main():
    try:
        command = json.loads(sys.stdin.buffer.read())["tool_input"]["command"]
    except (ValueError, KeyError, TypeError):
        return
    if not isinstance(command, str):
        return
    try:
        reason = problem(command)
    except Exception:  # 読めない文は、push の語があるときだけ止める（かっこの重なりが深すぎるときなど）
        reason = PUSH_HELP if "push" in command else None
    if reason:
        sys.stdout.buffer.write(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": reason,
        }}, ensure_ascii=False).encode("utf-8"))


if __name__ == "__main__":
    main()
