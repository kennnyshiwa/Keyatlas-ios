# HTML content/WebKit regression

Stages the **unmodified production** RichTextEditorView.swift into an isolated iOS
framework, with real WKWebView (no mocked height evaluator). No app/user credentials.

```sh
python3 Tests/HTMLContentContract/run.py /tmp/html-contract-new 'platform=iOS Simulator,id=<available-device-uuid>'
```

A custom URL scheme deliberately never completes its first image. The test verifies
long text expands before the image finishes, height updates do not trigger another
HTML load, later content growth updates height, and replacement short content can
shrink. A40s setup ceiling allows cold simulator WebKit process startup; image
completion is never used to satisfy the test. Existing output directories refused.
