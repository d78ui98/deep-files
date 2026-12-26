//! How the notepad shows two kinds of file (macos/Sources/RustyFiles/NotepadPreview.swift): JSON in
//! VS Code's colours, and Markdown as GitHub shows it.
//!
//! A Markdown file may come from anywhere. The page made here has no scripts, loads nothing from
//! the network, and holds only HTML written by this file or by comrak: tags in the text itself are
//! taken apart and put together again from a list of harmless ones. The web view it is shown in has
//! scripts off and allows no navigation, so each of the two walls holds without the other.

use std::fmt::Write;

use comrak::nodes::{AstNode, NodeValue};
use comrak::{Arena, Options};

use crate::notepad::NotepadError;

// ---- JSON

/// What a stretch of JSON is; the Swift side has a colour for each.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
#[repr(u8)]
enum Kind {
    Key,
    Text,
    Number,
    Word,
    Escape,
    Invalid,
    Comment,
    /// Brackets, by depth: VS Code colours pairs in turn with three colours.
    Bracket1,
    Bracket2,
    Bracket3,
}

struct Lexer<'a> {
    s: &'a str,
    /// Byte position, and the same place counted in UTF-16 units, as AppKit counts.
    at: usize,
    at16: u32,
    out: Vec<u8>,
}

impl Lexer<'_> {
    fn peek(&self) -> Option<char> {
        self.s[self.at..].chars().next()
    }
    fn next(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.at += c.len_utf8();
        self.at16 += c.len_utf16() as u32;
        Some(c)
    }
    fn skip_while(&mut self, f: impl Fn(char) -> bool) {
        while self.peek().is_some_and(&f) {
            self.next();
        }
    }
    /// The stretch from `from` to here: start (u32), then length (24 bits) and kind (8 bits).
    fn put(&mut self, mut from: u32, kind: Kind) {
        while from < self.at16 {
            let len = (self.at16 - from).min(0xFF_FFFF);
            self.out.extend_from_slice(&from.to_le_bytes());
            self.out.extend_from_slice(&(len << 8 | kind as u32).to_le_bytes());
            from += len;
        }
    }

    /// A string from its opening quote. One that is not closed ends with its line.
    fn string(&mut self, kind: Kind) {
        let mut from = self.at16;
        self.next();
        while let Some(c) = self.peek() {
            match c {
                '\n' | '\r' => break,
                '"' => {
                    self.next();
                    break;
                }
                '\\' => {
                    self.put(from, kind);
                    from = self.at16;
                    self.next();
                    let ok = match self.peek() {
                        Some('"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't') => {
                            self.next();
                            true
                        }
                        Some('u') => {
                            self.next();
                            (0..4).all(|_| self.peek().is_some_and(|c| c.is_ascii_hexdigit()) && self.next().is_some())
                        }
                        Some(c) if c != '\n' && c != '\r' => {
                            self.next();
                            false
                        }
                        _ => false,
                    };
                    self.put(from, if ok { Kind::Escape } else { Kind::Invalid });
                    from = self.at16;
                }
                _ => {
                    self.next();
                }
            }
        }
        self.put(from, kind);
    }
}

fn is_number(s: &str) -> bool {
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    let s = s.strip_prefix('-').unwrap_or(s);
    let (mantissa, exp) = s.split_once(['e', 'E']).map_or((s, None), |(m, e)| (m, Some(e)));
    let (whole, part) = mantissa.split_once('.').map_or((mantissa, None), |(w, p)| (w, Some(p)));
    digits(whole)
        && (whole == "0" || !whole.starts_with('0'))
        && part.is_none_or(digits)
        && exp.is_none_or(|e| digits(e.strip_prefix(['+', '-']).unwrap_or(e)))
}

/// The coloured stretches of `text`, in order, eight bytes each (see `Lexer::put`). Never fails:
/// JSON being typed is unfinished most of the time.
fn tokens(text: &str) -> Vec<u8> {
    let mut l = Lexer { s: text, at: 0, at16: 0, out: Vec::with_capacity(text.len()) };
    // the open brackets; in an object, whether a key comes next
    let mut open: Vec<char> = Vec::new();
    let mut key_next = false;
    while let Some(c) = l.peek() {
        let from = l.at16;
        match c {
            ' ' | '\t' | '\n' | '\r' | '\u{FEFF}' => {
                l.next();
            }
            '"' => l.string(if key_next { Kind::Key } else { Kind::Text }),
            '{' | '[' => {
                l.next();
                l.put(from, [Kind::Bracket1, Kind::Bracket2, Kind::Bracket3][open.len() % 3]);
                open.push(c);
                key_next = c == '{';
            }
            '}' | ']' => {
                l.next();
                if open.last() == Some(&if c == '}' { '{' } else { '[' }) {
                    open.pop();
                    l.put(from, [Kind::Bracket1, Kind::Bracket2, Kind::Bracket3][open.len() % 3]);
                } else {
                    l.put(from, Kind::Invalid);
                }
                key_next = false;
            }
            ':' => {
                l.next();
                key_next = false;
            }
            ',' => {
                l.next();
                key_next = open.last() == Some(&'{');
            }
            '/' if l.s[l.at..].starts_with("//") => {
                l.skip_while(|c| c != '\n' && c != '\r');
                l.put(from, Kind::Comment);
            }
            '/' if l.s[l.at..].starts_with("/*") => {
                let end = l.s[l.at + 2..].find("*/").map_or(l.s.len(), |i| l.at + 2 + i + 2);
                while l.at < end {
                    l.next();
                }
                l.put(from, Kind::Comment);
            }
            _ => {
                let start = l.at;
                l.next();
                l.skip_while(|c| !c.is_whitespace() && !matches!(c, ',' | ':' | '{' | '}' | '[' | ']' | '"' | '/'));
                let word = &l.s[start..l.at];
                let kind = match word {
                    "true" | "false" | "null" => Kind::Word,
                    w if is_number(w) => Kind::Number,
                    _ => Kind::Invalid,
                };
                l.put(from, kind);
            }
        }
    }
    l.out
}

#[uniffi::export]
pub fn notepad_json_tokens(text: String) -> Vec<u8> {
    tokens(&text)
}

// ---- Markdown

fn escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(c),
        }
    }
    out
}

/// The scheme of an address, lower case; None for a relative one. Browsers skip white space and
/// control characters in it, so they do not hide one here.
fn scheme(url: &str) -> Option<String> {
    let u: String = url.chars().filter(|c| !c.is_whitespace() && !c.is_control()).collect();
    let end = u.find([':', '/', '?', '#', '\\'])?;
    (u.as_bytes()[end] == b':').then(|| u[..end].to_lowercase())
}

/// `//host/…` goes to the network as well.
fn names_host(url: &str) -> bool {
    let u: String = url.chars().filter(|c| !c.is_whitespace() && !c.is_control()).take(2).collect();
    matches!(u.as_str(), "//" | "\\\\" | "/\\" | "\\/")
}

fn link_ok(url: &str) -> bool {
    scheme(url).is_none_or(|s| matches!(s.as_str(), "http" | "https" | "mailto"))
}

/// Only pictures that lie beside the file.
fn image_ok(url: &str) -> bool {
    !url.trim().is_empty() && scheme(url).is_none() && !names_host(url)
}

/// In place of a picture that is not loaded: its description.
fn no_image(alt: &str) -> String {
    let alt = if alt.trim().is_empty() { "image" } else { alt.trim() };
    format!("<span class=\"noimg\">{}</span>", escape(alt))
}

/// The tags kept from HTML inside Markdown, a subset of the ones GitHub keeps.
const TAGS: &[&str] = &[
    "a", "abbr", "b", "bdo", "blockquote", "br", "caption", "center", "cite", "code", "dd", "del", "details", "dfn", "div", "dl", "dt", "em",
    "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i", "img", "ins", "kbd", "li", "mark", "ol", "p", "picture", "pre", "q", "rp",
    "rt", "ruby", "s", "samp", "small", "span", "strike", "strong", "sub", "summary", "sup", "table", "tbody", "td", "tfoot", "th", "thead", "tr",
    "tt", "ul", "var", "wbr",
];
const ATTRIBUTES: &[&str] =
    &["align", "alt", "colspan", "dir", "height", "href", "id", "lang", "name", "open", "rowspan", "src", "start", "title", "valign", "width"];

/// The entities that stand in attributes; any other is shown as it is written, never decoded, so
/// nothing can hide an address behind one.
fn unescape(s: &str) -> String {
    s.replace("&quot;", "\"").replace("&#39;", "'").replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&")
}

struct Tag {
    name: String,
    closing: bool,
    attributes: Vec<(String, String)>,
    /// Bytes it takes up.
    len: usize,
}

/// The tag at the start of `s`, which begins with '<'.
fn parse_tag(s: &str) -> Option<Tag> {
    let b = s.as_bytes();
    let mut i = 1;
    let closing = b.get(i) == Some(&b'/');
    i += closing as usize;
    let from = i;
    while b.get(i).is_some_and(|c| c.is_ascii_alphanumeric() || *c == b'-') {
        i += 1;
    }
    if i == from || !b[from].is_ascii_alphabetic() {
        return None;
    }
    let name = s[from..i].to_ascii_lowercase();
    let mut attributes = Vec::new();
    loop {
        while b.get(i).is_some_and(|c| c.is_ascii_whitespace() || *c == b'/') {
            i += 1;
        }
        match b.get(i)? {
            b'>' => return Some(Tag { name, closing, attributes, len: i + 1 }),
            b'<' => return None,
            _ => {}
        }
        let from = i;
        // a name starts with anything, so there is always at least one byte of progress
        i += 1;
        while b.get(i).is_some_and(|c| !c.is_ascii_whitespace() && !matches!(c, b'=' | b'>' | b'/' | b'<')) {
            i += 1;
        }
        let key = s.get(from..i)?.to_ascii_lowercase();
        let mut j = i;
        while b.get(j).is_some_and(u8::is_ascii_whitespace) {
            j += 1;
        }
        let mut value = String::new();
        if b.get(j) == Some(&b'=') {
            j += 1;
            while b.get(j).is_some_and(u8::is_ascii_whitespace) {
                j += 1;
            }
            let quote = b.get(j).copied()?;
            if quote == b'"' || quote == b'\'' {
                let end = j + 1 + s[j + 1..].find(quote as char)?;
                value = unescape(&s[j + 1..end]);
                i = end + 1;
            } else {
                let from = j;
                while b.get(j).is_some_and(|c| !c.is_ascii_whitespace() && *c != b'>') {
                    j += 1;
                }
                value = unescape(&s[from..j]);
                i = j;
            }
        }
        attributes.push((key, value));
    }
}

/// HTML written in the Markdown, made again from the harmless parts of it.
fn clean(html: &str) -> String {
    let mut out = String::with_capacity(html.len());
    let mut rest = html;
    while let Some(at) = rest.find('<') {
        out.push_str(&rest[..at]);
        rest = &rest[at..];
        if let Some(r) = rest.strip_prefix("<!--") {
            rest = r.find("-->").map_or("", |i| &r[i + 3..]);
            continue;
        }
        let Some(t) = parse_tag(rest) else {
            out.push_str("&lt;");
            rest = &rest[1..];
            continue;
        };
        rest = &rest[t.len..];
        if !t.closing && matches!(t.name.as_str(), "script" | "style") {
            // their contents are no text to read
            let lower = rest.to_ascii_lowercase();
            rest = lower.find(&format!("</{}", t.name)).map_or("", |i| &rest[i..]);
            continue;
        }
        if !TAGS.contains(&t.name.as_str()) {
            continue;
        }
        if t.closing {
            let _ = write!(out, "</{}>", t.name);
            continue;
        }
        let get = |k: &str| t.attributes.iter().find(|a| a.0 == k).map_or("", |a| a.1.as_str());
        if t.name == "img" && !image_ok(get("src")) {
            out.push_str(&no_image(get("alt")));
            continue;
        }
        let _ = write!(out, "<{}", t.name);
        for (k, v) in &t.attributes {
            let ok = ATTRIBUTES.contains(&k.as_str())
                && match k.as_str() {
                    "href" => t.name == "a" && link_ok(v),
                    "src" => t.name == "img",
                    _ => true,
                };
            if ok {
                let _ = write!(out, " {k}=\"{}\"", escape(v));
            }
        }
        out.push('>');
    }
    out.push_str(rest);
    out
}

fn options() -> Options<'static> {
    let mut o = Options::default();
    // GitHub's own additions to CommonMark
    o.extension.strikethrough = true;
    o.extension.table = true;
    o.extension.autolink = true;
    o.extension.tasklist = true;
    o.extension.footnotes = true;
    o.extension.alerts = true;
    o.extension.header_id_prefix = Some(String::new());
    o.extension.front_matter_delimiter = Some("---".into());
    // comrak would drop every tag; `clean` has been over them before it writes
    o.render.r#unsafe = true;
    o.render.gfm_quirks = true;
    // GitHub's class names, by which its style sheet leaves out the bullets
    o.render.tasklist_classes = true;
    o
}

fn plain_text<'a>(node: &'a AstNode<'a>) -> String {
    let mut s = String::new();
    for n in node.descendants() {
        match &n.data.borrow().value {
            NodeValue::Text(t) => s.push_str(t),
            NodeValue::Code(c) => s.push_str(&c.literal),
            NodeValue::SoftBreak | NodeValue::LineBreak => s.push(' '),
            _ => {}
        }
    }
    s
}

fn body(text: &str) -> Result<String, NotepadError> {
    let options = options();
    let arena = Arena::new();
    let root = comrak::parse_document(&arena, text, &options);
    let nodes: Vec<&AstNode> = root.descendants().collect();
    for n in nodes {
        let mut alt = None;
        if let NodeValue::Image(i) = &n.data.borrow().value
            && !image_ok(&i.url)
        {
            alt = Some(plain_text(n));
        }
        let mut data = n.data.borrow_mut();
        match &mut data.value {
            NodeValue::HtmlBlock(b) => b.literal = clean(&b.literal),
            NodeValue::HtmlInline(s) => *s = clean(s),
            NodeValue::Link(l) if !link_ok(&l.url) => l.url = String::new(),
            NodeValue::FrontMatter(s) => {
                let html = format!("<pre><code>{}</code></pre>\n", escape(s.trim()));
                data.value = NodeValue::Raw(html);
            }
            _ => {}
        }
        if let Some(alt) = alt {
            data.value = NodeValue::Raw(no_image(&alt));
            drop(data);
            let children: Vec<_> = n.children().collect();
            children.iter().for_each(|c| c.detach());
        }
    }
    let mut out = String::with_capacity(text.len() * 2);
    comrak::format_html(root, &options, &mut out).map_err(|e| NotepadError::Io { message: e.to_string() })?;
    Ok(out)
}

/// A whole page for a Markdown text. Light or dark follows the view it is shown in.
#[uniffi::export]
pub fn notepad_markdown(text: String) -> Result<String, NotepadError> {
    // on a stack of its own size: deep nesting takes more than a dispatch thread has
    let body = std::thread::Builder::new()
        .stack_size(64 << 20)
        .spawn(move || body(&text))
        .map_err(NotepadError::from)?
        .join()
        .map_err(|_| NotepadError::Io { message: "the Markdown could not be read".into() })??;
    // The policy comes first: it holds for everything after it.
    Ok(format!(
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; \
         img-src deepfiles-note:; style-src 'nonce-page'; base-uri 'none'; form-action 'none'\"><style nonce=\"page\">{}\n{}</style></head>\
         <body class=\"markdown-body\">{body}</body></html>",
        include_str!("../assets/github-markdown.css"),
        "html{background:#fff}@media(prefers-color-scheme:dark){html{background:#0d1117}}\
         body.markdown-body{box-sizing:border-box;max-width:980px;margin:0 auto;padding:28px 40px;min-height:100vh}\
         .noimg{padding:1px 6px;border:1px solid var(--borderColor-default);border-radius:6px;color:var(--fgColor-muted);font-size:85%}\
         @media(max-width:600px){body.markdown-body{padding:16px}}"
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(text: &str) -> Vec<(String, Kind)> {
        let units: Vec<u16> = text.encode_utf16().collect();
        let mut last = 0;
        let all = [
            Kind::Key, Kind::Text, Kind::Number, Kind::Word, Kind::Escape, Kind::Invalid, Kind::Comment, Kind::Bracket1, Kind::Bracket2, Kind::Bracket3,
        ];
        tokens(text)
            .chunks_exact(8)
            .map(|t| {
                let start = u32::from_le_bytes(t[..4].try_into().unwrap()) as usize;
                let word = u32::from_le_bytes(t[4..].try_into().unwrap());
                let end = start + (word >> 8) as usize;
                assert!(start >= last && end > start && end <= units.len(), "{start}..{end} after {last} in {}", units.len());
                last = end;
                (String::from_utf16_lossy(&units[start..end]), all[(word & 0xFF) as usize])
            })
            .collect()
    }

    #[test]
    fn json_is_told_apart() {
        use Kind::*;
        let t = |s: &str, k| (s.to_string(), k);
        assert_eq!(
            read("{\"😀 k\": [\"a\\n\\q\", -1.5e+3, true, 01], // c\n\"b\": {}}"),
            vec![
                t("{", Bracket1), t("\"😀 k\"", Key), t("[", Bracket2), t("\"a", Text), t("\\n", Escape), t("\\q", Invalid), t("\"", Text),
                t("-1.5e+3", Number), t("true", Word), t("01", Invalid), t("]", Bracket2), t("// c", Comment), t("\"b\"", Key),
                t("{", Bracket2), t("}", Bracket2), t("}", Bracket1),
            ]
        );
        // half typed: the string ends with its line, and the next line is read as usual
        assert_eq!(read("{\"a\": \"half\n\"b\": 1"), vec![t("{", Bracket1), t("\"a\"", Key), t("\"half", Text), t("\"b\"", Text), t("1", Number)]);
        assert_eq!(read("]"), vec![t("]", Invalid)]);
        assert_eq!(read("/* open"), vec![t("/* open", Comment)]);
        assert_eq!(read("\"\\u12"), vec![t("\"", Text), t("\\u12", Invalid)]);
        assert!(read("").is_empty());
    }

    /// Every file of github.com/nst/JSONTestSuite: `RF_JSON_SUITE=<test_parsing folder>`.
    #[test]
    #[ignore = "needs the suite's files"]
    fn json_test_suite() {
        let dir = std::env::var("RF_JSON_SUITE").unwrap();
        let (mut n, mut valid) = (0, 0);
        for f in std::fs::read_dir(dir).unwrap() {
            let f = f.unwrap();
            let text = String::from_utf8_lossy(&std::fs::read(f.path()).unwrap()).into_owned();
            let marked = read(&text).iter().any(|t| t.1 == Kind::Invalid);
            let name = f.file_name().into_string().unwrap();
            if name.starts_with("y_") {
                assert!(!marked, "{name} is valid JSON");
                valid += 1;
            }
            n += 1;
        }
        println!("{n} files, {valid} valid ones without a mark");
        assert!(n > 300);
    }

    #[test]
    fn github_markdown() {
        let b = |s: &str| body(s).unwrap();
        assert!(b("| a | b |\n|---|:-:|\n| 1 | 2 |").contains("<td align=\"center\">2</td>"));
        assert!(b("- [x] done").contains("contains-task-list") && b("- [x] done").contains("checked"));
        assert!(b("~~no~~").contains("<del>no</del>"));
        assert!(b("> [!WARNING]\n> careful").contains("markdown-alert-warning"));
        assert!(b("see https://example.com").contains("href=\"https://example.com\""));
        assert!(b("# A Title").contains("id=\"a-title\""));
        assert!(b("a[^1]\n\n[^1]: note").contains("footnote"));
        assert!(b("---\ntitle: <x>\n---\n# T").starts_with("<pre><code>---\ntitle: &lt;x&gt;"));
        assert!(b("![pic](img/a b.png)\n\n![pic](<img/a b.png>)").contains("<img src=\"img/a%20b.png\" alt=\"pic\""));
        assert!(b("<p align=\"center\"><img src='x.png' width=40 alt=\"a &amp; b\"></p>").contains("<p align=\"center\"><img src=\"x.png\" width=\"40\" alt=\"a &amp; b\"></p>"));
        assert!(b("<details open><summary>More</summary>\n\ntext\n\n</details>").contains("<details open=\"\"><summary>More</summary>"));
    }

    #[test]
    fn nothing_harmful_is_left() {
        for bad in [
            "<script>alert(1)</script>", "<SCRIPT src=//evil.test/a.js></SCRIPT>", "<img src=x onerror=alert(1)>", "<svg/onload=alert(1)>",
            "<iframe src=\"https://evil.test\"></iframe>", "[a](javascript:alert(1))", "[a](JaVa\tScript:alert(1))", "<a href=\"java&#115;cript:alert(1)\">a</a>",
            "<a href=\" javascript:alert(1)\">a</a>", "<a href='java\nscript:alert(1)'>a</a>", "[a](data:text/html,<script>1</script>)", "[a](file:///etc/passwd)",
            "![a](https://evil.test/p.png)", "![a](//evil.test/p.png)", "<img src=\"https://evil.test/p.png\">", "<img src=\"\\\\evil.test/p.png\">",
            "<img src=\"data:image/png;base64,AAAA\">", "<img srcset=\"https://evil.test/p.png\">", "<meta http-equiv=refresh content=\"0;url=https://evil.test\">",
            "<base href=\"https://evil.test/\">", "<link rel=stylesheet href=https://evil.test/a.css>", "<style>@import 'https://evil.test'</style>",
            "<form action=https://evil.test><input name=a></form>", "<div style=\"background:url(https://evil.test)\">", "<a href=x \"onclick=alert(1)>a</a>",
            "<p title=\"><script>alert(1)</script>\">", "<<script>script>alert(1)</script>", "<!--><script>alert(1)</script>-->", "a <img src=x onerror=alert(1)> b",
            "<object data=x></object><embed src=x>", "<video src=https://evil.test/v poster=https://evil.test/p></video>", "<script\n>x</script\n>",
        ] {
            let out = body(bad).unwrap();
            // the tags the page would really have: text shows as &lt;…
            for tag in out.split('<').skip(1) {
                let tag = tag.split('>').next().unwrap().to_lowercase();
                let name = tag.trim_start_matches('/').split(|c: char| !c.is_ascii_alphanumeric()).next().unwrap();
                assert!(TAGS.contains(&name), "{bad:?} -> {out:?}");
                for word in [" on", "javascript:", "data:", "file:", "evil", "style", "srcset"] {
                    // a quoted title may say anything
                    let bare = tag.split("title=").next().unwrap();
                    assert!(!bare.contains(word), "{bad:?} -> {out:?}");
                }
            }
        }
        let page = notepad_markdown("x".into()).unwrap();
        assert!(page.find("Content-Security-Policy").unwrap() < page.find("<style").unwrap());
    }

    #[test]
    fn deep_nesting_does_not_crash() {
        // from a small stack, as a dispatch thread has
        std::thread::Builder::new()
            .stack_size(512 << 10)
            .spawn(|| {
                for s in [">".repeat(20_000), "[".repeat(50_000), "*a ".repeat(20_000), "- ".repeat(5_000), "<".repeat(20_000), "<div ".repeat(20_000)] {
                    let _ = notepad_markdown(s);
                }
                let _ = notepad_json_tokens("[".repeat(500_000));
            })
            .unwrap()
            .join()
            .unwrap();
    }

    /// GitHub's own specification: `RF_GFM_SPEC=<spec.txt of github/cmark-gfm>`. comrak with the same
    /// settings as the preview, without what GitHub adds after the specification.
    #[test]
    #[ignore = "needs the specification's text"]
    fn gfm_specification() {
        let spec = std::fs::read_to_string(std::env::var("RF_GFM_SPEC").unwrap()).unwrap().replace('→', "\t");
        let (mut n, mut other) = (0, Vec::new());
        for (i, ex) in spec.split("\n```````````````````````````````` example").skip(1).enumerate() {
            let ex = ex.split("\n````````````````````````````````").next().unwrap();
            let (flags, ex) = ex.split_once('\n').unwrap();
            if flags.contains("disabled") {
                continue;
            }
            let (md, want) = if let Some(want) = ex.strip_prefix(".\n") { ("", want) } else { ex.split_once("\n.\n").or_else(|| ex.strip_suffix("\n.").map(|m| (m, ""))).unwrap() };
            let mut o = options();
            o.extension.header_id_prefix = None;
            o.extension.front_matter_delimiter = None;
            o.extension.footnotes = false;
            o.extension.alerts = false;
            o.render.tasklist_classes = false;
            for (name, on) in [
                ("table", &mut o.extension.table), ("strikethrough", &mut o.extension.strikethrough), ("autolink", &mut o.extension.autolink),
                ("tasklist", &mut o.extension.tasklist),
            ] {
                *on = flags.contains(name);
            }
            let got = comrak::markdown_to_html(&format!("{md}\n"), &o);
            n += 1;
            if got.trim_end() != want.trim_end() {
                other.push(format!("#{} {flags}\n{md}\n--- want\n{want}\n--- got\n{got}", i + 1));
            }
        }
        println!("{} of {n} examples as in the specification", n - other.len());
        other.iter().for_each(|o| println!("{o}"));
        assert!(n > 600 && other.len() < 10);
    }
}
