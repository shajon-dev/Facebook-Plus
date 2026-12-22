#!/usr/bin/env python3
"""Facebook Plus doctor — find bugs in the repository's tracked sources.

    doctor.py                    every check
    doctor.py --only compile     one or more checks by name
    doctor.py --list             what the checks are
    doctor.py --changed          only files that differ from HEAD
    doctor.py -v                 every finding, not the first few

WHAT THIS REPLACES, AND WHY

It replaces scripts/verify.py and scripts/audit.py, which had drifted into
answering different questions about different file sets. verify.py walked the
filesystem, so it checked build droppings and scratch copies as readily as
sources; audit.py kept its own index of the host app and its own source parser.
Between them they also missed the one failure this project actually hit: on
2026-11-21 `make check` reported 128 clean compilations while `make` failed to
link, because a function the inline assembly called had C++ linkage. A tool that
claims to find bugs has to link.

So the file set here is everything git would carry: what it tracks, plus what
is written but not added yet. Both listings respect .gitignore and neither
descends into a submodule, so .theos output, .temp scratch, packages/ and
vendored clones stay out without a skip list. Waiting for `git add` was its own
bug: a new file would pass every check and then fail the moment it was added.

The checks are ordered by how early they catch a mistake, and each is
independent: a missing host app disables the host-app checks and nothing else.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import glob
import os
import json
import base64
import re
import shutil
import subprocess
import zipfile
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
THEOS = Path(os.environ.get("THEOS", Path.home() / "theos"))
LOGOS = THEOS / "bin" / "logos.pl"

SOURCE_SUFFIXES = (".m", ".mm", ".xm", ".x", ".c")

# theos's own warning flags, from `make -n`. -Werror is the one that matters: it
# is how an unused variable built only for a trace becomes a build failure.
THEOS_WARNINGS = [
    "-Wall",
    "-Werror",
    "-Wno-deprecated-declarations",
    "-Wno-unused-command-line-argument",
]

WIDTH = 80


def divider() -> None:
    print("-" * WIDTH)


def plus(message: str) -> None:
    print(f"[+] {message}")


def minus(message: str) -> None:
    print(f"[-] {message}")


def block(text: str) -> None:
    """Indent a tool's own output so it reads as quoted, not as our own."""
    for line in text.splitlines():
        print(f"    {line}")


class Finding:
    """One thing that is wrong, located precisely enough to go and fix."""

    def __init__(self, rule: str, message: str, path=None, line: int = 0, detail: str = ""):
        self.rule = rule
        self.message = message
        self.path = path
        self.line = line
        self.detail = detail

    def __str__(self) -> str:
        where = ""
        if self.path:
            where = str(self.path)
            if self.line:
                where += f":{self.line}"
            where += " "
        return f"{where}[{self.rule}] {self.message}"


class Repo:
    """The repository, as git sees it.

    Every check takes its file list from here. Asking git is the whole point: it
    excludes .theos output, .temp scratch, packages/, vendored clones, submodule
    contents and anything gitignored, without a hand-maintained skip list to
    fall out of date.
    """

    def __init__(self, root: Path = REPO):
        self.root = root
        self._cache: dict[Path, str] = {}

    def _git(self, *args: str) -> list[str]:
        res = subprocess.run(
            ["git", "-C", str(self.root), *args],
            capture_output=True, text=True, errors="replace", check=False,
        )
        if res.returncode != 0:
            return []
        return [l for l in res.stdout.splitlines() if l]

    def tracked(self) -> list[Path]:
        """Tracked files, and the ones written but not added yet.

        A file is checked from the moment it exists rather than the moment
        someone remembers to add it. --exclude-standard keeps the ignored
        directories out, and neither listing descends into a submodule.
        """
        names = self._git("ls-files") + self._git("ls-files", "--others", "--exclude-standard")
        return [self.root / p for p in dict.fromkeys(names)]

    def changed(self) -> set[Path]:
        """Tracked files that differ from HEAD, plus files added to the index."""
        names = self._git("diff", "--name-only", "HEAD")
        return {self.root / n for n in names}

    def untracked_sources(self) -> list[Path]:
        """Checked like the rest, but named: a file nobody has added yet is
        where a new bug most often is, and it is easy to forget to add it."""
        names = self._git("ls-files", "--others", "--exclude-standard")
        return sorted(self.root / n for n in names
                      if Path(n).suffix in SOURCE_SUFFIXES)

    def sources(self, only_changed: bool = False) -> list[Path]:
        files = [p for p in self.tracked() if p.suffix in SOURCE_SUFFIXES and p.is_file()]
        if only_changed:
            changed = self.changed()
            files = [p for p in files if p in changed]
        return sorted(files)

    def text(self, path: Path) -> str:
        """File contents, read once per run."""
        if path not in self._cache:
            try:
                self._cache[path] = path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                self._cache[path] = ""
        return self._cache[path]

    def rel(self, path: Path) -> Path:
        try:
            return path.relative_to(self.root)
        except ValueError:
            return path

    @staticmethod
    def strip_comments(text: str) -> str:
        """Blank out comments, keeping every newline and every string literal.

        Comments have to go, because this project documents in prose the very
        patterns the rules look for, and a rule that matches its own
        documentation reports the explanation as the bug. String literals have
        to STAY: a preference key's value and an FBPL key live inside them, so
        blanking them makes every one of those checks silently find nothing —
        which is how the first draft of this file reported 47 keys as undefined
        and no missing localizations at all.

        Line numbers survive because each removed character becomes a space.
        """
        out = []
        i, n = 0, len(text)
        while i < n:
            two = text[i:i + 2]
            if two == "//":
                j = text.find("\n", i)
                j = n if j < 0 else j
                out.append(" " * (j - i))
                i = j
            elif two == "/*":
                j = text.find("*/", i + 2)
                j = n if j < 0 else j + 2
                out.append("".join(ch if ch == "\n" else " " for ch in text[i:j]))
                i = j
            else:
                out.append(text[i])
                i += 1
        return "".join(out)


class Toolchain:
    """clang, the SDK, logos, and the four configurations this project ships.

    src/PluginsInject/ is compiled twice — into the tweak and into
    FBPNotifyBridge.dylib — under different defines, and a change that is clean
    in one can fail -Werror in the other. Checking one configuration is checking
    half the build.
    """

    CONFIGS = ("tweak", "tweak+diag", "bridge", "bridge+diag")

    def __init__(self, repo: Repo):
        self.repo = repo
        self.clang = self._find_clang()
        self.sdk = self._find_sdk()
        self.min_ios = self._min_ios()

    @staticmethod
    def _find_clang() -> str:
        res = subprocess.run(["xcrun", "--find", "clang"], capture_output=True, text=True, errors="replace", check=False)
        if res.returncode == 0 and res.stdout.strip():
            return res.stdout.strip()
        return "clang"

    def _find_sdk(self) -> str:
        """The SDK theos builds against, so a check matches the build.

        FBP_SDK=xcode asks for Xcode's current iphoneos SDK instead, which is how
        to find out early what a newer SDK will say.
        """
        if os.environ.get("FBP_SDK") == "xcode":
            res = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"],
                                 capture_output=True, text=True, errors="replace", check=False)
            if res.returncode == 0 and Path(res.stdout.strip()).is_dir():
                return res.stdout.strip()

        def version_key(path: str):
            m = re.search(r"iPhoneOS([\d.]+)\.sdk", os.path.basename(path))
            return tuple(int(x) for x in m.group(1).split(".")) if m else (0,)

        sdks = sorted(glob.glob(str(THEOS / "sdks" / "iPhoneOS*.sdk")), key=version_key)
        if sdks:
            return sdks[-1]
        res = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"],
                             capture_output=True, text=True, errors="replace", check=False)
        return res.stdout.strip() if res.returncode == 0 else ""

    def _min_ios(self) -> str:
        """The deployment target, read from the Makefile rather than hardcoded."""
        makefile = self.repo.root / "Makefile"
        if makefile.exists():
            m = re.search(r"^TARGET\s*:?=\s*\S+:\S+:\S+:([\d.]+)",
                          makefile.read_text(encoding="utf-8"), re.M)
            if m:
                return m.group(1)
        return "15.1"

    def version(self) -> str:
        control = self.repo.root / "control"
        if control.exists():
            for line in control.read_text(encoding="utf-8").splitlines():
                if line.startswith("Version:"):
                    return line.split(":", 1)[1].strip()
        return "0.0.0"

    def configurations(self, sources: list[Path], which: str | None = None):
        """(name, files, defines) per configuration, from the tracked file list.

        Which sources belong to which target is decided by path, exactly as the
        two Makefiles list them: everything under src/ builds into the tweak,
        and the bridge builds its own source plus the shared PluginsInject and
        fishhook sources.
        """
        src = self.repo.root / "src"
        bridge_src = self.repo.root / "FBPNotifyBridge" / "src"
        shared = (src / "PluginsInject", src / "Core" / "fishhook")

        def under(path: Path, *roots: Path) -> bool:
            return any(root in path.parents for root in roots)

        tweak_files = [p for p in sources if under(p, src)]
        bridge_files = [p for p in sources if under(p, bridge_src, *shared)]

        defines = [f'-DFBP_VERSION=@"{self.version()}"']
        bridge_defines = ["-DFBP_NOTIFY_BRIDGE=1"]
        all_configs = [
            ("tweak", tweak_files, defines),
            ("tweak+diag", tweak_files, defines + ["-DFBP_DIAG=1"]),
            ("bridge", bridge_files, bridge_defines),
            ("bridge+diag", bridge_files, bridge_defines + ["-DFBP_DIAG=1"]),
        ]
        if not which:
            return [c for c in all_configs if c[1]]
        return [c for c in all_configs if c[0] == which or c[0].startswith(which + "+")]

    def include_dirs(self) -> list[str]:
        """Every directory a sibling header could live in, from tracked files."""
        dirs = {str(self.repo.root)}
        for path in self.repo.tracked():
            if path.suffix in (".h", ".hpp") or path.suffix in SOURCE_SUFFIXES:
                dirs.add(str(path.parent))
        return sorted(dirs)

    def base_command(self, tmpdir: str) -> list[str]:
        cmd = [
            self.clang,
            "-fsyntax-only",
            "-target", f"arm64-apple-ios{self.min_ios}",
            "-isysroot", self.sdk,
            "-I" + str(THEOS / "include"),
            "-I" + str(THEOS / "include" / "iphone"),
            "-I" + str(THEOS / "vendor" / "include"),
            "-I" + str(THEOS / "include" / "_fallback"),
            "-I" + tmpdir,
            "-F" + str(Path(self.sdk) / "System" / "Library" / "Frameworks"),
            "-F" + str(Path(self.sdk) / "System" / "Library" / "PrivateFrameworks"),
            "-F" + str(THEOS / "vendor" / "lib"),
            "-F" + str(THEOS / "vendor" / "lib" / "iphone" / "rootless"),
            "-DTARGET_IPHONE=1",
            "-DDEBUG",
            "-fobjc-arc",
            "-ferror-limit=0",
        ] + THEOS_WARNINGS
        for inc in self.include_dirs():
            cmd += ["-I", inc]
        return cmd

    @staticmethod
    def language_for(path: Path) -> str:
        if path.suffix == ".c":
            return "c"
        if path.suffix in (".mm", ".xm"):
            return "objective-c++"
        return "objective-c"


class Check:
    """A named, independent pass over the repository."""

    name = "check"
    summary = ""

    def run(self, ctx: "Doctor") -> list[Finding]:
        raise NotImplementedError


class CompileCheck(Check):
    name = "compile"
    summary = "typecheck every source, in all four shipped configurations"

    def run(self, ctx: "Doctor") -> list[Finding]:
        tool, repo = ctx.toolchain, ctx.repo
        configs = tool.configurations(ctx.sources, ctx.config)
        if not configs:
            return [Finding(self.name, f"no such configuration: {ctx.config}")]

        findings: list[Finding] = []
        with tempfile.TemporaryDirectory() as tmpdir:
            base = tool.base_command(tmpdir)
            for name, files, defines in configs:
                ctx.detail(f"{name}: {len(files)} file(s)  {' '.join(defines)}")
                with concurrent.futures.ThreadPoolExecutor(max_workers=ctx.jobs) as pool:
                    futures = {
                        pool.submit(self._one, tool, base, defines, tmpdir, path): path
                        for path in files
                    }
                    for future in concurrent.futures.as_completed(futures):
                        path, errors, output = future.result()
                        rel = repo.rel(path)
                        if errors:
                            findings.append(Finding(
                                self.name, f"does not compile in {name}",
                                path=rel, detail=output))
                        else:
                            ctx.detail(f"ok {rel}")
        return findings

    @staticmethod
    def _one(tool: Toolchain, base: list[str], defines: list[str], tmpdir: str, path: Path):
        """Typecheck one file, preprocessing Logos sources first."""
        to_check = path
        lang = tool.language_for(path)

        if path.suffix in (".xm", ".x"):
            suffix = ".mm" if path.suffix == ".xm" else ".m"
            generated = Path(tmpdir) / (path.name + suffix)
            res = subprocess.run(["perl", str(LOGOS), str(path)],
                                 capture_output=True, text=True, errors="replace", check=False)
            if res.returncode != 0:
                return path, 1, f"Logos preprocessor failed:\n{res.stderr.strip()}"
            # Logos emits #line directives pointing back at the original, so
            # clang reports the real file and line, not the generated copy.
            generated.write_text(res.stdout, encoding="utf-8")
            to_check = generated

        cmd = base + defines + ["-x", lang, str(to_check)]
        res = subprocess.run(cmd, capture_output=True, text=True, errors="replace", check=False)
        output = (res.stderr or "").strip()
        errors = len(re.findall(r":\d+:\d+: error:", output))
        if res.returncode != 0 and errors == 0:
            errors = 1
        return path, errors, output


class LinkCheck(Check):
    """The step `make check` never did.

    A typecheck sees one translation unit at a time, so it cannot see a symbol
    that nothing defines. On 2026-11-21 that gap cost a build: inline assembly
    called `_FBPFdsDecide` while the C++ compiler had given the function a
    mangled name, 128 files typechecked clean, and the link failed. This runs
    the real thing and reports what the linker said.
    """

    name = "link"
    summary = "build and link both targets, which a typecheck cannot do"

    TARGETS = (
        ("tweak", ["make"]),
        ("bridge", ["make", "-C", "FBPNotifyBridge/src", "FINALPACKAGE=1"]),
    )

    def run(self, ctx: "Doctor") -> list[Finding]:
        findings: list[Finding] = []
        for name, cmd in self.TARGETS:
            ctx.detail(f"{name}: {' '.join(cmd)}")
            res = subprocess.run(cmd, cwd=str(ctx.repo.root),
                                 capture_output=True, text=True, errors="replace", check=False)
            if res.returncode == 0:
                continue
            combined = (res.stdout or "") + (res.stderr or "")
            # Undefined symbols are the interesting case and the verbose one:
            # keep the linker's own lines, which name the symbol, the object it
            # was referenced from, and often the fix.
            lines = [l for l in combined.splitlines()
                     if "Undefined symbol" in l or "error:" in l
                     or l.strip().startswith('"') or "referenced from" in l
                     or "possibly missing" in l]
            findings.append(Finding(
                self.name, f"[{name}] failed to build",
                detail="\n".join(lines[:40]) or combined.strip()[-2000:]))
        return findings


class SourceIndex:
    """What the tweak's own sources say, parsed once.

    Everything here reads comment-stripped text, so a rule cannot match the
    prose that documents it.
    """

    HOOK = re.compile(r"^\s*%hook\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)
    GROUP = re.compile(r"^\s*%group\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)
    INIT = re.compile(r"%init\(\s*([A-Za-z_][A-Za-z0-9_]*)")
    FBPL = re.compile(r'FBPL\(\s*@"([^"]+)"')
    KEY_DECL = re.compile(r"^extern\s+NSString\s*\*const\s+(FBPKey[A-Za-z0-9_]*)\s*;", re.M)
    KEY_DEF = re.compile(r'^NSString\s*\*const\s+(FBPKey[A-Za-z0-9_]*)\s*=\s*@"([^"]+)"', re.M)
    KEY_USE = re.compile(r"\b(FBPKey[A-Za-z0-9_]*)\b")
    ICON = re.compile(r'@"([a-z][a-z0-9]*(?:\.[a-z0-9]+)+)"')
    # %init(Group, Placeholder = cls) binds a stand-in class name declared in
    # our own sources to whatever the runtime resolved. The placeholder is
    # deliberately not a real class, so it must never be reported as missing.
    BOUND = re.compile(r"%init\([^)]*?([A-Za-z_][A-Za-z0-9_]*)\s*=")

    def __init__(self, repo: Repo, sources: list[Path]):
        self.repo = repo
        self.sources = sources
        self.clean = {p: Repo.strip_comments(repo.text(p)) for p in sources}
        headers = [p for p in repo.tracked() if p.suffix == ".h" and p.is_file()]
        self.clean.update({p: Repo.strip_comments(repo.text(p)) for p in headers})

    def lines(self, path: Path) -> list[str]:
        return self.clean[path].splitlines()

    def declared_keys(self) -> dict[str, Path]:
        found = {}
        for path, text in self.clean.items():
            for name in self.KEY_DECL.findall(text):
                found[name] = path
        return found

    def defined_keys(self) -> dict[str, tuple[str, Path]]:
        found = {}
        for path, text in self.clean.items():
            for name, value in self.KEY_DEF.findall(text):
                found[name] = (value, path)
        return found

    def key_uses(self) -> dict[str, set[Path]]:
        uses: dict[str, set[Path]] = {}
        for path, text in self.clean.items():
            if path.suffix == ".h":
                continue
            for name in self.KEY_USE.findall(text):
                uses.setdefault(name, set()).add(path)
        return uses

    def bound_placeholders(self) -> set[str]:
        return {m for text in self.clean.values() for m in self.BOUND.findall(text)}

    def localization_uses(self) -> list[tuple[str, Path, int]]:
        out = []
        for path, text in self.clean.items():
            for i, line in enumerate(text.splitlines(), 1):
                for key in self.FBPL.findall(line):
                    out.append((key, path, i))
        return out


class PrefCheck(Check):
    """A preference that is declared, defined, defaulted and read — or named."""

    name = "prefs"
    summary = "every FBPKey is declared, defined, given a default and read"

    def run(self, ctx: "Doctor") -> list[Finding]:
        index, repo = ctx.index, ctx.repo
        declared = index.declared_keys()
        defined = index.defined_keys()
        uses = index.key_uses()
        findings: list[Finding] = []

        for name, path in sorted(declared.items()):
            if name not in defined:
                findings.append(Finding(
                    self.name, f"{name} is declared but never defined",
                    path=repo.rel(path)))
        for name, (_, path) in sorted(defined.items()):
            if name not in declared:
                findings.append(Finding(
                    self.name, f"{name} is defined but never declared",
                    path=repo.rel(path)))

        # Only boolean switches: a key read through FBPEnabled() reads as NO
        # when it has no registered default, which silently disables a feature
        # that is supposed to ship on. A string preference legitimately has no
        # entry in that table, so flagging those would be noise.
        prefs_impl = repo.root / "src" / "Core" / "FBPPrefs.m"
        defaults = index.clean.get(prefs_impl, "")
        boolean = {m for text in index.clean.values()
                   for m in re.findall(r"FBPEnabled\(\s*(FBPKey[A-Za-z0-9_]*)", text)}
        for name in sorted(boolean & set(defined)):
            if defaults and name not in defaults:
                findings.append(Finding(
                    self.name,
                    f"{name} is read with FBPEnabled() but has no registered default — "
                    f"it reads as NO until someone sets it",
                    path=repo.rel(prefs_impl)))

        # A key read nowhere but its own definition is a switch wired to
        # nothing: the UI offers it and no code consults it.
        core = {repo.root / "src" / "Core" / "FBPlus.m", repo.root / "src" / "Core" / "FBPlus.h"}
        for name, (_, path) in sorted(defined.items()):
            readers = uses.get(name, set()) - core
            if not readers:
                findings.append(Finding(
                    self.name, f"{name} is never read outside its own definition",
                    path=repo.rel(path)))
        return findings


class StringCheck(Check):
    """Every lookup resolves, and every translation agrees with Base.

    A key missing from a translation is not a fault: FBPLocalizedString falls
    back to Base, which is what lets a language ship before it is finished. The
    two faults are a key no catalog should carry at all, and a translated line
    whose format specifiers do not match the one the code formats against.

    That second one is why this check exists past Base. -stringWithFormat: does
    not know what a string was translated into: it reads its arguments in the
    order the string asks for them. A line that lost a %@, or that swapped a %@
    and a %lu, reads an integer as a pointer in that language and nowhere else.
    """

    name = "strings"
    summary = "every FBPL(@\"…\") resolves, and every catalog agrees with Base"

    # %@, %lu, %1$@ and the rest, but never a literal %%.
    FORMAT = re.compile(r"%(\d+\$)?[-+ #0]*[\d*]*(?:\.[\d*]+)?"
                        r"(hh|h|ll|l|q|L|z|t|j)?([@a-zA-Z])")

    @classmethod
    def specifiers(cls, value: str) -> list[str]:
        """The conversions a line asks for, in the order it asks for them."""
        return [f"%{length or ''}{conversion}"
                for _, length, conversion in cls.FORMAT.findall(value.replace("%%", ""))]

    @staticmethod
    def entries(text: str) -> dict[str, str]:
        return dict(re.findall(r'^\s*"([^"]+)"\s*=\s*"(.*)"\s*;\s*$', text, re.M))

    def lint(self, path: Path, ctx: "Doctor") -> str | None:
        """What plutil says is wrong with a catalog, or None.

        `.strings` is the old NeXTSTEP format, not an XML plist — plistlib
        refuses it outright, so validity comes from plutil (which does read it)
        and the keys from a line scan. Getting this wrong makes the check report
        the catalog as broken and every lookup as missing.
        """
        result = subprocess.run(["plutil", "-lint", str(path)],
                                capture_output=True, text=True, errors="replace", check=False)
        return None if result.returncode == 0 else (result.stdout or result.stderr).strip()

    def run(self, ctx: "Doctor") -> list[Finding]:
        localizations = ctx.repo.root / "Localizations"
        base = localizations / "Base.lproj" / "Localizable.strings"
        if not base.exists():
            return [Finding(self.name, "Base.lproj/Localizable.strings is missing",
                            path=ctx.repo.rel(base))]
        broken = self.lint(base, ctx)
        if broken:
            return [Finding(self.name,
                            f"Base.lproj/Localizable.strings is not a valid catalog: {broken}",
                            path=ctx.repo.rel(base))]

        strings = self.entries(base.read_text(encoding="utf-8"))
        catalog = set(strings)

        findings = []
        for key, path, line in ctx.index.localization_uses():
            if key not in catalog:
                findings.append(Finding(
                    self.name, f'FBPL(@"{key}") has no entry in Base.lproj',
                    path=ctx.repo.rel(path), line=line))

        untranslated: dict[str, int] = {}
        for catalogue in sorted(localizations.glob("*.lproj/Localizable.strings")):
            if catalogue == base:
                continue
            language = catalogue.parent.name
            broken = self.lint(catalogue, ctx)
            if broken:
                findings.append(Finding(
                    self.name, f"{language} is not a valid catalog: {broken}",
                    path=ctx.repo.rel(catalogue)))
                continue

            text = catalogue.read_text(encoding="utf-8")
            translated = self.entries(text)
            lines = {key: number for number, key in
                     ((n, m.group(1)) for n, m in
                      ((n, re.match(r'^\s*"([^"]+)"\s*=', raw))
                       for n, raw in enumerate(text.splitlines(), 1)) if m)}

            for key in sorted(set(translated) - catalog):
                findings.append(Finding(
                    self.name,
                    f'"{key}" is in {language} and not in Base, so nothing can ask for it',
                    path=ctx.repo.rel(catalogue), line=lines.get(key)))

            for key in sorted(set(translated) & catalog):
                wanted = self.specifiers(strings[key])
                got = self.specifiers(translated[key])
                if wanted == got:
                    continue
                # A translator may reorder, but only with positional
                # specifiers, which is the one case where order stops mattering.
                positional = any("$" in piece for piece in (wanted + got))
                if positional and sorted(wanted) == sorted(got):
                    continue
                findings.append(Finding(
                    self.name,
                    f'"{key}" in {language} formats {" ".join(got) or "nothing"} '
                    f'where Base formats {" ".join(wanted) or "nothing"}',
                    path=ctx.repo.rel(catalogue), line=lines.get(key)))

            missing = len(catalog - set(translated))
            if missing:
                untranslated[language.removesuffix(".lproj")] = missing

        # Not a fault: a missing line falls back to Base, which is what lets a
        # language ship before it is finished. Said plainly anyway, because a
        # backlog nobody is shown is a backlog nobody clears.
        if not untranslated:
            ctx.note(f"all {len(catalog)} keys are translated in every language")
        else:
            counts = set(untranslated.values())
            languages = len(untranslated)
            if len(counts) == 1:
                behind = counts.pop()
                ctx.note(f"{behind} of {len(catalog)} keys are still untranslated, "
                         f"in all {languages} languages")
            else:
                worst = ", ".join(f"{name} {behind}" for name, behind
                                  in sorted(untranslated.items(),
                                            key=lambda pair: -pair[1]))
                ctx.note(f"untranslated of {len(catalog)} keys, by language: {worst}")
        return findings


class LintCheck(Check):
    """Rules this repository learned the hard way.

    Each one is here because it shipped as a bug, not because it reads badly.
    """

    name = "lint"
    summary = "repository rules whose violations have shipped before"

    # The installers re-run for every image dyld loads — 781 of them in one
    # device launch — so anything an FBPInit* function logs outside an FBP_ONCE
    # is logged once per image. It has happened twice. The first time, five
    # reports sitting NEXT to their FBP_ONCE filled a 4,000-line log; the
    # second, a device export from 2026-11-21 came back with 9,171 of its
    # 10,000 lines spent on the same five, and nothing left of the session the
    # report was about.
    #
    # So the rule is the whole installer, not the line after FBP_ONCE: inside
    # an FBPInit*, the only way to say something is FBPLogOnce. That covers the
    # failure branch too, which is where both survivors of the narrower rule
    # were found — "class not found" repeats just as happily as "installed".
    INSTALLER = re.compile(r"^(?:void|static\s+void)\s+(FBPInit\w+)\s*\([^)]*\)\s*\{", re.M)
    PREMAIN_HINT = ("UIScreen", "UIView", "UIWindow", "UIImageView", "UIApplication",
                    "CALayer", "CAMetalLayer", "AVPlayerLayer",
                    "AVSampleBufferDisplayLayer")
    # Class-level only. -respondsToSelector: on an instance is safe: by the time
    # one exists the class has been initialized.
    RESOLVERS_HINT = ("class_getInstanceMethod", "class_getClassMethod",
                      "instancesRespondToSelector:")
    # The same hazard with the class named outright rather than looked up:
    # [UIScreen instancesRespondToSelector:...] or UIView.class. The check
    # above keys on the quoted name and so cannot see this one.
    PREMAIN_SEND = re.compile(
        r"\[\s*(?:%s)\s+\w|\b(?:%s)\s*\.\s*class\b"
        % ("|".join(PREMAIN_HINT), "|".join(PREMAIN_HINT)))
    UNGUARDED = re.compile(r"\b(FBPLog|FBPTraceLine|FBPTraceEmit|FBPDiag|FBPDiagFail)\s*\(")

    @staticmethod
    def _block_end(text: str, open_brace: int) -> int:
        """Index just past the brace at open_brace's matching close."""
        depth = 0
        for i in range(open_brace, len(text)):
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
                if depth == 0:
                    return i + 1
        return len(text)

    def _guarded_spans(self, body: str) -> list[tuple[int, int]]:
        """The FBP_ONCE blocks inside body, as (start, end) offsets."""
        spans = []
        for m in re.finditer(r"FBP_ONCE\([^)]*\)", body):
            brace = body.find("{", m.end())
            if brace < 0:
                continue
            spans.append((m.start(), self._block_end(body, brace)))
        return spans

    def run(self, ctx: "Doctor") -> list[Finding]:
        findings: list[Finding] = []
        for path in ctx.sources:
            text = ctx.index.clean[path]
            rel = ctx.repo.rel(path)
            for m in self.INSTALLER.finditer(text):
                start = text.index("{", m.end() - 1)
                end = self._block_end(text, start)
                body = text[start:end]
                spans = self._guarded_spans(body)
                for call in self.UNGUARDED.finditer(body):
                    at = call.start()
                    if any(lo <= at < hi for lo, hi in spans):
                        continue
                    line = text.count("\n", 0, start + at) + 1
                    findings.append(Finding(
                        self.name,
                        f"{m.group(1)} logs outside an FBP_ONCE — use FBPLogOnce, "
                        "or every image dyld loads logs it again",
                        path=rel, line=line,
                        detail=body[at:body.find("\n", at)].strip()))

        # An installer runs from a dyld initializer, before main. Asking the
        # objc runtime to resolve a method on a UIKit or Core Animation class
        # runs that class's +initialize, and +[UIScreen initialize] waits on a
        # UIKit dispatch_once that cannot finish yet: the launch watchdog kills
        # the app at twenty seconds. Read the method lists instead.
        #
        # Checked per file rather than per line, because the class name and the
        # resolver are rarely on the same line: the name is usually passed to a
        # helper. A file that both installs hooks and names a UIKit class is the
        # place this can happen, so a raw resolver anywhere in it is the flag.
        for path in ctx.sources:
            text = ctx.index.clean[path]
            if not self.INSTALLER.search(text):
                continue
            if not any(f'"{c}"' in text for c in self.PREMAIN_HINT):
                continue
            for i, line in enumerate(text.splitlines(), 1):
                hit = next((r for r in self.RESOLVERS_HINT if r in line), None)
                if not hit:
                    continue
                findings.append(Finding(
                    self.name,
                    f"{hit} in a file that installs hooks and names a UIKit "
                    "class: resolving a selector runs +initialize and can hang "
                    "the launch watchdog. Walk the method lists instead",
                    path=ctx.repo.rel(path), line=i, detail=line.strip()[:110]))

        # Scoped to the installer bodies rather than to the whole file: one
        # message to a UIKit class runs its +initialize, but the same message
        # after launch is ordinary and must not be reported.
        for path in ctx.sources:
            text = ctx.index.clean[path]
            for m in self.INSTALLER.finditer(text):
                start = text.index("{", m.end() - 1)
                body = text[start:self._block_end(text, start)]
                for send in self.PREMAIN_SEND.finditer(body):
                    at = start + send.start()
                    findings.append(Finding(
                        self.name,
                        f"{m.group(1)} sends a message to a UIKit class: that "
                        "runs its +initialize, and +[UIScreen initialize] "
                        "cannot finish before main, so the launch hangs until "
                        "the watchdog. Ask objc_getClass and the method lists",
                        path=ctx.repo.rel(path),
                        line=text.count("\n", 0, at) + 1,
                        detail=text[at:text.find("\n", at)].strip()[:110]))

        # The sideload redirects must ask whether this process actually holds
        # the entitlement before rewriting anything: on a jailbroken App Store
        # install they do hold it, and redirecting moves the session somewhere
        # the notification extension never looks.
        for name in ("src/PluginsInject/SideloadFix.xm",
                     "FBPNotifyBridge/src/FBPNotifyBridge.mm"):
            path = ctx.repo.root / name
            text = ctx.index.clean.get(path)
            if text is None:
                continue
            if "containerURLForSecurityApplicationGroupIdentifier" in text \
                    and "fbpShouldLeaveAppGroupAlone" not in text:
                findings.append(Finding(
                    self.name,
                    "container redirect does not check whether this signature holds "
                    "the group (fbpShouldLeaveAppGroupAlone)",
                    path=ctx.repo.rel(path)))
        return findings


class HostApp:
    """The extracted Facebook app's Objective-C class list, cached.

    Optional by design: without the extracted app, or without radare2, the one
    check that needs it says so and the rest of the run is unaffected.

    The index comes from radare2's class listing, not from `nm`. That is not a
    preference — `nm` only reports classes with an exported symbol, which most
    of Facebook's are not, and the first draft of this file used it and declared
    thirty working hooks dead, FBBaseAppDelegate among them. A check that reports
    working code as broken is worse than no check.

    Building the index reads every Mach-O image in the bundle and takes the best
    part of a minute, so it is cached next to the app and rebuilt only when an
    image changes.
    """

    # The IPA the app is extracted from, when it is still around. It names
    # every image the bundle really has, which is the only way to tell a class
    # that is gone from one that is in an image nobody unzipped.
    IPA = REPO / "test" / "com.facebook.Facebook.ipa"

    def __init__(self, root: Path = REPO / ".temp" / "facebook"):
        self.root = root
        self.cache = root / ".doctor-classes.json"
        self._classes: set[str] | None = None

    def missing_images(self, prefixes: tuple[str, ...]) -> list[str]:
        """Images the IPA carries that the extraction does not.

        Only the ones that could hold a class this check would judge: the app
        itself and the frameworks named for the owner of those prefixes. The
        vendored libraries beside them carry nobody's classes but their own, and
        demanding those would stand the check down on every run.

        A class lives in exactly one image, so a half-unzipped bundle answers
        "no such class" for every class in the half that is not there. That is
        not a weaker check, it is a wrong one: it put a live sidebar hook on the
        execution list, whose class ships in FBRarelyUsedFramework and whose own
        comment says so. Where the IPA is still here the extraction is held to
        it, and the check stands down rather than guessing.

        App extensions are not required. Their classes are their own, the tweak
        hooks none of them, and demanding them would mean the check never runs.
        """
        if not self.IPA.is_file():
            return []
        try:
            with zipfile.ZipFile(self.IPA) as ipa:
                names = ipa.namelist()
        except (OSError, zipfile.BadZipFile):
            return []

        wanted = []
        for name in names:
            parts = name.split("/")
            if not parts or parts[0] != "Payload":
                continue
            # A bundle's binary carries the bundle's own name, which is what
            # tells it apart from the plists and assets beside it.
            if len(parts) == 3 and parts[1].endswith(".app"):
                if parts[2] == parts[1][: -len(".app")]:
                    wanted.append(name)
            elif len(parts) == 5 and parts[2] == "Frameworks" and parts[3].endswith(".framework"):
                if parts[4] == parts[3][: -len(".framework")] and parts[4].startswith(prefixes):
                    wanted.append(name)
        return sorted(n for n in wanted if not (self.root / n).is_file())

    @property
    def available(self) -> bool:
        return self.root.is_dir() and bool(self._radare2())

    @staticmethod
    def _radare2() -> str | None:
        for name in ("r2", "radare2"):
            found = shutil.which(name)
            if found:
                return found
        return None

    def _images(self) -> list[Path]:
        """Every Mach-O image in the bundle: the app, its frameworks, its appexes."""
        images = []
        for path in sorted(self.root.rglob("*")):
            if not path.is_file() or path.suffix:
                continue
            try:
                with path.open("rb") as handle:
                    magic = handle.read(4)
            except OSError:
                continue
            if magic in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
                images.append(path)
        return images

    def _stamp(self, images: list[Path]) -> str:
        return "|".join(f"{p.relative_to(self.root)}:{p.stat().st_size}" for p in images)

    def classes(self) -> set[str]:
        if self._classes is not None:
            return self._classes

        images = self._images()
        stamp = self._stamp(images)
        if self.cache.exists():
            try:
                cached = json.loads(self.cache.read_text(encoding="utf-8"))
                if cached.get("stamp") == stamp:
                    self._classes = set(cached["classes"])
                    return self._classes
            except (OSError, ValueError, KeyError):
                pass

        r2 = self._radare2()
        found: set[str] = set()
        for image in images:
            res = subprocess.run(
                [r2, "-e", "scr.color=0", "-qc", "icq", str(image)],
                capture_output=True, text=True, errors="replace", check=False,
            )
            for line in res.stdout.splitlines():
                # icq prints one class per line as
                #
                #     0x1000198f8 [0x100004a24 - 0x10000ab28] objc Name Super
                #
                # so the name is the token after the language. A category
                # arrives as Class(Category) and its class still counts; a Swift
                # class arrives as Module.Class, and the bare name is recorded
                # too because the sources hook whichever spelling resolves.
                parts = line.split()
                for marker in ("objc", "swift"):
                    if marker in parts:
                        index = parts.index(marker)
                        if index + 1 < len(parts):
                            name = parts[index + 1].split("(", 1)[0]
                            if name:
                                found.add(name)
                                if "." in name:
                                    found.add(name.rsplit(".", 1)[-1])
                        break
        self._classes = found
        try:
            self.cache.write_text(
                json.dumps({"stamp": stamp, "classes": sorted(found)}), encoding="utf-8")
        except OSError:
            pass
        return found


class HookCheck(Check):
    name = "hooks"
    summary = "every %hook names a class the host app actually has"

    def run(self, ctx: "Doctor") -> list[Finding]:
        app = ctx.host
        if not app.root.is_dir():
            ctx.skip(f"no extracted app at {ctx.repo.rel(app.root)}")
            return []
        if not app.available:
            ctx.skip("radare2 is not on PATH, so the class list cannot be read")
            return []
        missing = app.missing_images(self.OWNED_PREFIXES)
        if missing:
            names = ", ".join(Path(name).name for name in missing[:3])
            if len(missing) > 3:
                names += f", and {len(missing) - 3} more"
            ctx.skip(f"the extracted app is missing {names}; a class living "
                     f"there would read here as absent")
            return []
        ctx.detail("indexing the host app's classes (cached after the first run)")
        classes = app.classes()
        if not classes:
            ctx.skip("no class could be read from the extracted app")
            return []

        placeholders = ctx.index.bound_placeholders()
        findings = []
        for path in ctx.sources:
            text = ctx.index.clean[path]
            for match in SourceIndex.HOOK.finditer(text):
                name = match.group(1)
                if name in classes or name in placeholders:
                    continue
                # A mangled Swift name is how the sources reach a Swift class;
                # r2 reports the same class as Module.Class, so compare the
                # decoded spelling as well.
                decoded = self.demangle_swift(name)
                if decoded and (decoded in classes or decoded.rsplit(".", 1)[-1] in classes):
                    continue
                # Only namespaces this check can actually judge. An Apple class
                # is hooked by name too and is not in the app's own images, so
                # a report there describes where the class lives, not the hook.
                if not name.startswith(self.OWNED_PREFIXES):
                    continue
                line = text[:match.start()].count("\n") + 1
                findings.append(Finding(
                    self.name,
                    f"%hook {name} — no such class in the extracted app "
                    f"(renamed, or the group never installs)",
                    path=ctx.repo.rel(path), line=line))
        return findings

    # Prefixes Meta owns. Everything else belongs to Apple or to a vendored
    # library, where "not in the app's images" is the normal state.
    OWNED_PREFIXES = ("FB", "META", "MSG", "FDS", "IG", "Luna", "Snacks", "MRC", "FNF")

    @staticmethod
    def demangle_swift(name: str) -> str | None:
        """_TtC18FBRADLConfigHelper18FBRADLConfigHelper -> Module.Class.

        Only the one shape the sources use: a class nested directly in a module.
        Anything else returns None rather than a guess.
        """
        if not name.startswith("_TtC"):
            return None
        rest, parts = name[4:], []
        while rest and rest[0].isdigit():
            digits = len(rest) - len(rest.lstrip("0123456789"))
            length = int(rest[:digits])
            parts.append(rest[digits:digits + length])
            rest = rest[digits + length:]
        return ".".join(parts) if len(parts) == 2 and not rest else None


class DeadCodeCheck(Check):
    """What is still in the tree but nothing reaches any more.

    The compiler already refuses an unused static function, so this looks only
    where it cannot: a %group that no %init installs, a localized string no
    source asks for, and a global function nothing calls. Each of those has
    been left behind here at least once, by a feature that was removed with its
    strings still in all eighteen catalogs.
    """

    name = "dead"
    summary = "nothing left behind: a %group nobody installs, a string nobody asks for"

    # A key can be built at the call site, as "download.job.stage." plus a
    # tail, so a literal prefix counts as a use. Two components at least: a
    # bare "row." or "footer." says nothing about which row.
    MIN_PREFIX_PARTS = 2

    DEFINITION = re.compile(
        r"^\s*(?:void|BOOL|id|NSString\s*\*|CGFloat)\s+(FBP[A-Za-z0-9_]*)\s*\([^;]*\)\s*\{", re.M)

    def run(self, ctx: "Doctor") -> list[Finding]:
        index, repo = ctx.index, ctx.repo
        findings: list[Finding] = []

        # A %group that is compiled and never installed. Its hooks look present
        # in the source and do nothing on the device.
        declared: dict[str, Path] = {}
        installed: set[str] = set()
        for path, text in index.clean.items():
            for name in index.GROUP.findall(text):
                declared.setdefault(name, path)
            installed.update(index.INIT.findall(text))
        for name, path in sorted(declared.items()):
            if name not in installed:
                findings.append(Finding(
                    self.name, f"%group {name} is never %init'ed, so its hooks never install",
                    path=repo.rel(path)))

        # A global function nothing calls. Counted across every source and
        # header, so one mention is the definition itself.
        sources = {p: t for p, t in index.clean.items()}
        blob = "\n".join(sources.values())
        for path, text in sources.items():
            for name in self.DEFINITION.findall(text):
                if len(re.findall(r"\b" + re.escape(name) + r"\b", blob)) <= 1:
                    findings.append(Finding(
                        self.name, f"{name} is defined and never called",
                        path=repo.rel(path)))

        # A string in the catalog that no source asks for, by name or by a
        # prefix it is built from.
        base = repo.root / "Localizations" / "Base.lproj" / "Localizable.strings"
        if not base.exists():
            return findings
        catalog = re.findall(r'^\s*"([^"]+)"\s*=',
                             base.read_text(encoding="utf-8"), re.M)
        asked = {key for key, _, _ in index.localization_uses()}
        for key in catalog:
            if key in asked or key in blob:
                continue
            parts = key.split(".")
            built = any(".".join(parts[:n]) + "." in blob
                        for n in range(len(parts) - 1, self.MIN_PREFIX_PARTS - 1, -1))
            if not built:
                findings.append(Finding(
                    self.name, f'"{key}" is in every catalog and no source asks for it',
                    path=repo.rel(base)))
        return findings


class CommentRatioCheck(Check):
    """At most 20 percent of a file's non-blank lines may be comments.

    The project is 80 percent code. A file that drifts past this is explaining
    its own history rather than its behaviour, and the history belongs in a
    commit message.
    """

    name = "comments"
    summary = "no file is more than 20 percent comments"

    CEILING = 20
    # Below this a single long comment swamps the ratio for no real benefit.
    FLOOR_LINES = 40

    def run(self, ctx: "Doctor") -> list[Finding]:
        findings: list[Finding] = []
        wanted = (".m", ".mm", ".h", ".xm", ".c")
        for path in ctx.repo.tracked():
            if path.suffix.lower() not in wanted or not path.is_file():
                continue
            try:
                lines = ctx.repo.text(path).splitlines()
            except OSError:
                continue
            code = [l for l in lines if l.strip()]
            if len(code) < self.FLOOR_LINES:
                continue
            comments = sum(1 for l in code if l.strip().startswith("//"))
            pct = 100 * comments // len(code)
            if pct <= self.CEILING:
                continue
            findings.append(Finding(
                self.name,
                f"{pct}% comments ({comments} of {len(code)} lines), ceiling is "
                f"{self.CEILING}%",
                path=ctx.repo.rel(path)))
        return findings


class ForeignNameCheck(Check):
    """No other tweak, product or developer is named anywhere in the repository.

    Studying another implementation is fine; naming it is not. The technique
    goes in the comment, the source does not.
    """

    name = "names"
    summary = "no other tweak is named in the tree or in recent commits"

    # Base64 so the list does not itself break the rule it enforces. Decode one
    # with `base64 -d` if you need to know what is being matched.
    NAMES = ("aXFmYWNl", "bmV4dXM=", "aXFm", "ZmJwcmVtaXVt", "Ymh0aWt0b2s=", "dXlvdQ==")
    # Whole words only, so an ordinary word is not mistaken for a product name.
    PATTERN = re.compile(
        r"\b(" + "|".join(base64.b64decode(n).decode() for n in NAMES) + r")\b",
        re.I)

    SKIP_DIRS = (".temp/", "test/", "preview/", ".agent/")

    def run(self, ctx: "Doctor") -> list[Finding]:
        findings: list[Finding] = []
        for path in ctx.repo.tracked():
            rel = str(ctx.repo.rel(path))
            if any(rel.startswith(d) for d in self.SKIP_DIRS):
                continue
            if path.suffix.lower() in (".png", ".jpg", ".car", ".ttf", ".otf"):
                continue
            try:
                text = ctx.repo.text(path)
            except (OSError, UnicodeDecodeError):
                continue
            for i, line in enumerate(text.splitlines(), 1):
                m = self.PATTERN.search(line)
                if m:
                    findings.append(Finding(
                        self.name,
                        f"names another tweak ({m.group(0)})",
                        path=rel, line=i, detail=line.strip()[:120]))
        # Commit messages are published too, so they are checked as well.
        # Record-separated, because a commit body contains blank lines and
        # splitting on those tears one message into pieces that match nothing.
        out = subprocess.run(
            ["git", "log", "-40", "--format=%H%x1f%B%x1e"],
            cwd=ctx.repo.root, capture_output=True, text=True)
        for entry in out.stdout.split("\x1e"):
            parts = entry.strip().split("\x1f", 1)
            if len(parts) != 2:
                continue
            m = self.PATTERN.search(parts[1])
            if m:
                findings.append(Finding(
                    self.name,
                    f"commit message names another tweak ({m.group(0)})",
                    detail=f"{parts[0][:8]} {parts[1].splitlines()[0][:70]}"))
        return findings


class YamlCheck(Check):
    """Every tracked YAML file parses.

    GitHub does not report a broken workflow or issue form: it ignores the file,
    so the first sign is a check that never runs or a form that never appears.
    Style rules are off. Line length and a leading document marker are
    preferences, not breakage.
    """

    name = "yaml"
    summary = "every tracked .yml parses, so GitHub will not quietly ignore it"

    RULES = ("{extends: default, rules: {line-length: disable, "
             "document-start: disable, truthy: disable, comments: disable}}")

    def run(self, ctx: "Doctor") -> list[Finding]:
        linter = shutil.which("yamllint")
        if not linter:
            ctx.skip("yamllint is not on PATH, so the YAML files were not read")
            return []
        files = [p for p in ctx.repo.tracked()
                 if p.suffix.lower() in (".yml", ".yaml") and p.is_file()]
        if not files:
            return []

        proc = subprocess.run([linter, "-f", "parsable", "-d", self.RULES,
                               *[str(path) for path in files]],
                              capture_output=True, text=True, check=False)
        findings = []
        for line in proc.stdout.splitlines():
            # yamllint's parsable form: path:line:column: [level] message
            parts = line.split(":", 3)
            if len(parts) < 4:
                continue
            where, row, _, message = parts
            findings.append(Finding(self.name, message.strip(),
                                    path=ctx.repo.rel(Path(where)),
                                    line=int(row) if row.isdigit() else 0))
        return findings


class Doctor:
    """Runs the checks and reports what they found."""

    CHECKS = (CompileCheck, LinkCheck, PrefCheck, StringCheck, LintCheck, HookCheck,
              DeadCodeCheck, CommentRatioCheck, ForeignNameCheck, YamlCheck)

    # Enough to act on without burying the summary; -v prints the rest.
    LIMIT = 25

    def __init__(self, args):
        self.repo = Repo()
        self.toolchain = Toolchain(self.repo)
        self.host = HostApp()
        self.verbose = args.verbose
        self.jobs = args.jobs or os.cpu_count() or 4
        self.config = args.config
        self.only_changed = args.changed
        self.sources = self.repo.sources(only_changed=args.changed)
        self.index = SourceIndex(self.repo, self.sources)
        self._only = {n.strip() for n in args.only.split(",")} if args.only else None

    def detail(self, message: str) -> None:
        """Progress, printed only when asked for. A clean run should say little."""
        if self.verbose:
            plus(message)

    def note(self, message: str) -> None:
        """Something true that is not a fault, and still has to be seen.

        A translation backlog is the case this exists for: reporting it as a
        finding would mean the run is never clean, and hiding it behind -v
        means nobody ever learns of it.
        """
        plus(message)

    def skip(self, reason: str) -> None:
        plus(f"Skipped: {reason}")

    def selected(self):
        for cls in self.CHECKS:
            if self._only is None or cls.name in self._only:
                yield cls()

    def run(self) -> int:
        divider()
        plus("FACEBOOK PLUS DOCTOR")
        divider()

        if not self.sources:
            minus("git tracks no source files here — nothing to check")
            divider()
            return 0

        plus(f"Sources: {len(self.sources)}"
             f"{' (changed only)' if self.only_changed else ''}")
        plus(f"Deployment Target: arm64-apple-ios{self.toolchain.min_ios}")
        plus(f"SDK: {self.toolchain.sdk or '(none found)'}")

        untracked = self.repo.untracked_sources()
        if untracked:
            plus(f"Checked but not added to git yet: "
                 f"{', '.join(str(self.repo.rel(p)) for p in untracked)}")

        findings: list[Finding] = []
        for check in self.selected():
            divider()
            plus(f"{check.name.upper()}: {check.summary}")
            found = check.run(self)
            findings.extend(found)
            if found:
                minus(f"{len(found)} finding(s)")
            else:
                plus("Clean")

        divider()
        if not findings:
            plus("No findings. Every tracked source compiles, links, and holds "
                 "to the repository's rules.")
            divider()
            return 0

        minus(f"{len(findings)} finding(s)")
        divider()
        shown = findings if self.verbose else findings[:self.LIMIT]
        for finding in shown:
            minus(str(finding))
            if finding.detail:
                block(finding.detail)
        if len(shown) < len(findings):
            plus(f"{len(findings) - len(shown)} more — re-run with -v to see them all")
        divider()
        return 1


def main() -> int:
    parser = argparse.ArgumentParser(
        prog="doctor.py",
        description="Find bugs in the repository's git-tracked sources.")
    parser.add_argument("--only", help="comma-separated check names (see --list)")
    parser.add_argument("--list", action="store_true", help="list the checks and exit")
    parser.add_argument("--changed", action="store_true",
                        help="only sources that differ from HEAD")
    parser.add_argument("--config", help="limit the compile check to one configuration")
    parser.add_argument("-j", "--jobs", type=int, help="parallel compile jobs")
    parser.add_argument("-v", "--verbose", action="store_true",
                        help="every file and every finding")
    args = parser.parse_args()

    if args.list:
        divider()
        plus("CHECKS")
        divider()
        for cls in Doctor.CHECKS:
            plus(f"{cls.name:<9} {cls.summary}")
        divider()
        return 0

    return Doctor(args).run()


if __name__ == "__main__":
    sys.exit(main())
