#!/usr/bin/env python3
"""Stage unmodified production source for real iOS WKWebView regression tests."""
from pathlib import Path
import shutil, subprocess, sys
here = Path(__file__).resolve().parent
out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=False)
(out / 'Sources').mkdir()
shutil.copy2(here.parents[1] / 'Sources/KeyAtlas/Views/Shared/RichTextEditorView.swift', out / 'Sources/RichTextEditorView.swift')
shutil.copy2(here / 'project.yml', out / 'project.yml')
shutil.copytree(here / 'Tests', out / 'Tests')
subprocess.run(['xcodegen', 'generate'], cwd=out, check=True)
subprocess.run(['xcodebuild', 'test', '-project', 'HTMLContentContract.xcodeproj', '-scheme', 'HTMLContentContract', '-destination', sys.argv[2], 'CODE_SIGNING_ALLOWED=NO'], cwd=out, check=True)
