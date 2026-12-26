#!/usr/bin/env python3
"""クラウドのセッションで、claude/ の枝への普通の push だけを通す。

.claude/settings.json の PreToolUse から、クラウド（CLAUDE_CODE_REMOTE が true）のときだけ呼ばれる。
Mac では動かない。止める形を並べると漏れるので、push は通す形だけを決めている。
うっかりを防ぐためのもので、わざと抜ける書き方や、Bash を使わない GitHub の道具までは止められない。
試験: python3 .claude/hooks/tests/push-guard-test.py
"""
import json
import re
import sys

PUSH_HELP = (
    "クラウドから送れるのは、claude/ で始まる枝だけです。枝の名前を省かずに、次の形で打ってください。強制の上書きはできません。\n"
    "  git push -u origin claude/<枝の名前>\n"
    "main へ入れるときは、本人に、GitHub の画面でのマージか、Mac での反映を頼んでください。"
)
API_HELP = (
    "GitHub の API や gh での、マージと、枝やファイルの直接の書き換えはできません。\n"
    "変更は claude/ の枝へ push し、main へ入れるのは本人に頼んでください。"
)

SHELLS = {"bash", "sh", "zsh", "dash"}
PROGRAMS = SHELLS | {"git", "gh", "curl", "eval"}
# 後ろに書いたコマンドを実行するもの。オプションは読み飛ばし、最初に出てくる PROGRAMS から判断する
LAUNCHERS = {"timeout", "nohup", "sudo", "env", "command", "exec", "nice", "xargs", "time", "stdbuf"}
KEYWORDS = {"if", "then", "elif", "else", "do", "while", "until", "!", "{", "}"}
GIT_OPTIONS_WITH_VALUE = {"-C", "-c", "--git-dir", "--work-tree", "--namespace"}
PUSH_OPTIONS = {"-u", "--set-upstream", "-q", "--quiet", "-v", "--verbose", "--progress"}
PUSH_TARGET = re.compile(r"(?:[\w./-]+:)?(?:refs/heads/)?claude/[\w./-]+")
CHANGES_BRANCH = re.compile(r"/(?:merges|merge-upstream|git/refs|contents|pulls/[^/]+/merge)(?=[/?]|$)")
CHANGES_BRANCH_GRAPHQL = re.compile(
    r"\b(?:mergePullRequest|enablePullRequestAutoMerge|mergeBranch|createCommitOnBranch|(?:create|update|delete)Refs?)\b"
)


class Shell:
    """シェルの文を先頭から1回だけ読み、実行されるコマンドを、語のリストに分ける。"""

    def __init__(self, text):
        self.text, self.at = text, 0
        self.commands, self.heredocs, self.waiting = [], [], []
        self.read_list(None)

    def read_list(self, closing):
        """closing（閉じかっこかバッククォート）か、文の終わりまで読む。"""
        text, words, word = self.text, [], None
        skip = None  # 次の語の扱い。redirect は捨て、heredoc は終わりの印として覚える

        def end_word():
            nonlocal word, skip
            if word is None:
                return
            if skip == "heredoc":
                self.waiting.append(word)
            elif skip is None:
                words.append(word)
            word = skip = None

        def end_command():
            nonlocal words, skip
            end_word()
            skip = None
            if words:
                self.commands.append(words)
            words = []

        while self.at < len(text):
            char = text[self.at]
            if char == closing:
                self.at += 1
                break
            if char == "\\":
                following = text[self.at + 1:self.at + 2]
                if following != "\n":
                    word = (word or "") + following
                self.at += 2
            elif char == "'":
                end = text.find("'", self.at + 1)
                end = len(text) if end < 0 else end
                word = (word or "") + text[self.at + 1:end]
                self.at = end + 1
            elif char == '"':
                word = (word or "") + self.read_double_quoted()
            elif char == "`" or text.startswith("$(", self.at):
                word = (word or "") + self.read_substitution()
            elif char == "#" and word is None:
                end = text.find("\n", self.at)
                self.at = len(text) if end < 0 else end
            elif char in "<>" or text.startswith("&>", self.at):
                if word is not None and word.isdigit():
                    word = None  # 2> の 2
                end_word()
                operator = re.compile(r"<<<|<<-?|&>>?|[<>]+[&|]?").match(text, self.at).group()
                self.at += len(operator)
                skip = "heredoc" if operator in ("<<", "<<-") else "redirect"
            elif char in ";&|()\n":
                end_command()
                self.at += 1
                if char == "(":
                    self.read_list(")")
                elif char == "\n":
                    self.read_heredocs()
            elif char.isspace():
                end_word()
                self.at += 1
            else:
                word = (word or "") + char
                self.at += 1
        end_command()

    def read_double_quoted(self):
        text, parts = self.text, []
        self.at += 1
        while self.at < len(text) and text[self.at] != '"':
            if text[self.at] == "\\":
                parts.append(text[self.at + 1:self.at + 2])
                self.at += 2
            elif text[self.at] == "`" or text.startswith("$(", self.at):
                parts.append(self.read_substitution())
            else:
                parts.append(text[self.at])
                self.at += 1
        self.at += 1
        return "".join(parts)

    def read_substitution(self):
        """$(...) と `...` の中もコマンドとして読む。結果の文字は分からないので $ を残す。"""
        backquote = self.text[self.at] == "`"
        self.at += 1 if backquote else 2
        self.read_list("`" if backquote else ")")
        return "$"

    def read_heredocs(self):
        for mark in self.waiting:
            lines = []
            while self.at < len(self.text):
                end = self.text.find("\n", self.at)
                end = len(self.text) if end < 0 else end
                line = self.text[self.at:end]
                self.at = end + 1
                if line.lstrip("\t") == mark:
                    break
                lines.append(line)
            self.heredocs.append("\n".join(lines))
        self.waiting = []


def problem(text, depth=0):
    """断る理由を返す。問題がなければ None。"""
    if depth > 5:
        return PUSH_HELP
    shell = Shell(text)
    scripts = []
    for words in shell.commands:
        words = program_words(words)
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
            flag = next((i for i, a in enumerate(args) if re.fullmatch(r"-\w*c", a)), None)
            if flag is not None:
                scripts += args[flag + 1:flag + 2]
            elif not [a for a in args if not a.startswith("-") and a != "pipefail"]:
                scripts += shell.heredocs  # bash <<EOF と cat <<EOF | bash は、本文が実行される
        if reason:
            return reason
    for script in scripts:
        reason = problem(script, depth + 1)
        if reason:
            return reason
    return None


def program_words(words):
    """if や FOO=1、timeout 60 などを除き、実際に動くプログラムから始まる語を返す。"""
    while words and (words[0] in KEYWORDS or re.match(r"\w+=", words[0])):
        words = words[1:]
    if words and words[0].rsplit("/", 1)[-1] in LAUNCHERS:
        start = next((i for i, w in enumerate(words) if w.rsplit("/", 1)[-1] in PROGRAMS), None)
        return [] if start is None else words[start:]
    return words


def git_problem(args):
    at = 0
    while at < len(args) and args[at].startswith("-"):
        at += 2 if args[at] in GIT_OPTIONS_WITH_VALUE else 1
    action, rest = args[at:at + 1], args[at + 1:]
    if action == ["send-pack"] or (action == ["subtree"] and "push" in rest):
        return PUSH_HELP
    if action != ["push"]:
        return None
    options = [a for a in rest if a.startswith("-")]
    places = [a for a in rest if not a.startswith("-")]
    fine = (
        set(options) <= PUSH_OPTIONS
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
    if plain[:1] != ["api"]:
        return None
    return api_problem(args, method_flags=r"-X|--method=?", data_flags=r"-[fF]|--field|--raw-field|--input")


def curl_problem(args):
    if not any("api.github.com" in a for a in args):
        return None
    return api_problem(args, method_flags=r"-[a-zA-Z]*X|--request=?", data_flags=r"-[a-zA-Z]*[dFT]|--data|--json|--form|--upload-file")


def api_problem(args, method_flags, data_flags):
    if any(CHANGES_BRANCH_GRAPHQL.search(a) for a in args):
        return API_HELP
    if not any(CHANGES_BRANCH.search(a) for a in args):
        return None
    for i, arg in enumerate(args):
        found = re.match(f"(?:{method_flags})(.*)$", arg)
        if found:
            method = found.group(1) or "".join(args[i + 1:i + 2])
            return None if method.upper() in ("GET", "HEAD") else API_HELP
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
    except RecursionError:  # かっこの重なりが深すぎて読めない
        reason = PUSH_HELP if "push" in command else None
    if reason:
        sys.stdout.buffer.write(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": reason,
        }}, ensure_ascii=False).encode("utf-8"))


if __name__ == "__main__":
    main()
