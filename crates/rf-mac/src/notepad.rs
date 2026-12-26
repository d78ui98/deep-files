//! The files behind the notepad window (macos/Sources/RustyFiles/Notepad.swift): reading any text
//! file, writing it back in the encoding and line endings it had, and keeping the unsaved tabs.
//! The editing itself is AppKit's text view.

use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use encoding_rs::{Encoding, UTF_8, UTF_16BE, UTF_16LE};

/// The largest file the notepad opens. Everything is in memory, once here and once in the text view.
const LIMIT: u64 = 20 << 20;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum NotepadError {
    /// A picture, a PDF, a program…
    #[error("not a text file")]
    NotText,
    #[error("larger than {limit} bytes")]
    TooLarge { limit: u64 },
    /// Another program wrote the file after it was opened here.
    #[error("changed on disk")]
    ChangedOnDisk,
    /// The file's encoding has no place for this character.
    #[error("{encoding} has no {character}")]
    Unencodable { character: String, encoding: String },
    #[error("not valid JSON: {message}")]
    BadJson { message: String },
    #[error("{message}")]
    Io { message: String },
}

impl From<std::io::Error> for NotepadError {
    fn from(e: std::io::Error) -> Self {
        NotepadError::Io { message: e.to_string() }
    }
}

type Result<T> = std::result::Result<T, NotepadError>;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum LineEnding {
    Lf,
    Crlf,
    Cr,
    /// More than one kind: the text keeps each line's own, and is written as it is.
    Mixed,
}

/// How a file's text is stored.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NotepadFormat {
    /// encoding_rs' name ("UTF-8", "UTF-16LE", "windows-1254").
    pub encoding: String,
    pub bom: bool,
    pub ending: LineEnding,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NotepadFile {
    /// With \n line ends, unless they are mixed.
    pub text: String,
    pub format: NotepadFormat,
    /// Says whether the file is still the one that was read.
    pub stamp: String,
    /// False: some bytes are not valid in the encoding, so saving would change them.
    pub exact: bool,
}

/// One tab as it is kept between runs. `text`: only for what is not in the file yet.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NotepadTab {
    pub path: Option<String>,
    pub text: Option<String>,
    pub format: NotepadFormat,
    pub stamp: String,
    pub active: bool,
}

fn stamp(m: &fs::Metadata) -> String {
    format!("{}.{}:{}", m.mtime(), m.mtime_nsec(), m.size())
}

fn ending_of(s: &str) -> LineEnding {
    let (mut lf, mut crlf, mut cr) = (false, false, false);
    let b = s.as_bytes();
    for (i, c) in b.iter().enumerate() {
        match c {
            b'\r' if b.get(i + 1) == Some(&b'\n') => crlf = true,
            b'\r' => cr = true,
            b'\n' if i == 0 || b[i - 1] != b'\r' => lf = true,
            _ => {}
        }
    }
    match (lf, crlf, cr) {
        (_, false, false) => LineEnding::Lf,
        (false, true, false) => LineEnding::Crlf,
        (false, false, true) => LineEnding::Cr,
        _ => LineEnding::Mixed,
    }
}

/// Bytes that only look like text: a NUL or many control characters in what they decode to.
fn is_binary(bytes: &[u8], text: &str) -> bool {
    if bytes.starts_with(b"%PDF-") || bytes.starts_with(b"PK\x03\x04") || text.contains('\0') {
        return true;
    }
    let controls = text.chars().filter(|c| c.is_control() && !matches!(c, '\t' | '\n' | '\r' | '\x0c' | '\x08' | '\x1b')).count();
    controls * 100 > text.chars().count()
}

fn encode(text: &str, f: &NotepadFormat) -> Result<Vec<u8>> {
    let enc = Encoding::for_label(f.encoding.as_bytes()).unwrap_or(UTF_8);
    // a tab may hold \r\n that was pasted in: the file still gets one kind of line end
    let text = match f.ending {
        LineEnding::Mixed => text.to_string(),
        e => {
            let t = if text.contains('\r') { text.replace("\r\n", "\n").replace('\r', "\n") } else { text.to_string() };
            match e {
                LineEnding::Crlf => t.replace('\n', "\r\n"),
                LineEnding::Cr => t.replace('\n', "\r"),
                _ => t,
            }
        }
    };
    let mut out = Vec::with_capacity(text.len() + 3);
    // encoding_rs only decodes UTF-16; its `encode` would write UTF-8 here
    if enc == UTF_16LE || enc == UTF_16BE {
        let put = |out: &mut Vec<u8>, u: u16| out.extend_from_slice(&if enc == UTF_16LE { u.to_le_bytes() } else { u.to_be_bytes() });
        if f.bom {
            put(&mut out, 0xFEFF);
        }
        text.encode_utf16().for_each(|u| put(&mut out, u));
        return Ok(out);
    }
    if enc == UTF_8 {
        if f.bom {
            out.extend_from_slice(b"\xEF\xBB\xBF");
        }
        out.extend_from_slice(text.as_bytes());
        return Ok(out);
    }
    let (bytes, _, bad) = enc.encode(&text);
    if bad {
        let c = text.chars().find(|c| enc.encode(c.encode_utf8(&mut [0; 4])).2).unwrap_or('?');
        return Err(NotepadError::Unencodable { character: c.to_string(), encoding: f.encoding.clone() });
    }
    out.extend_from_slice(&bytes);
    Ok(out)
}

fn decode(bytes: &[u8]) -> Result<(String, NotepadFormat, bool)> {
    let (mut enc, mut bom) = rf_core::textload::detect(&bytes[..bytes.len().min(64 * 1024)]);
    // `detect` saw only the start: a letter of an old code page may come later
    if enc == UTF_8 && bom == 0 && std::str::from_utf8(bytes).is_err() {
        let at = std::str::from_utf8(bytes).map_or_else(|e| e.valid_up_to(), |_| 0);
        // from a line's start, so that the guess sees whole words
        let from = bytes[..at].iter().rposition(|b| *b == b'\n').map_or(0, |i| i + 1);
        (enc, bom) = rf_core::textload::detect(&bytes[from..bytes.len().min(from + 64 * 1024)]);
        if bom != 0 {
            (enc, bom) = (UTF_8, 0);
        }
    }
    let (text, _) = enc.decode_without_bom_handling(&bytes[bom..]);
    if is_binary(bytes, &text) {
        return Err(NotepadError::NotText);
    }
    let format = NotepadFormat { encoding: enc.name().to_string(), bom: bom > 0, ending: ending_of(&text) };
    let text = match format.ending {
        LineEnding::Crlf => text.replace("\r\n", "\n"),
        LineEnding::Cr => text.replace('\r', "\n"),
        _ => text.into_owned(),
    };
    let exact = encode(&text, &format).is_ok_and(|b| b == bytes);
    Ok((text, format, exact))
}

/// Reads a text file. `turkish`: the hint for guessing an old code page.
#[uniffi::export]
pub fn notepad_load(path: String, turkish: bool) -> Result<NotepadFile> {
    rf_core::textload::set_locale_hint(if turkish { Some(b"tr") } else { None });
    let mut file = File::open(&path)?;
    let meta = file.metadata()?;
    // a pipe or a device would never end
    if !meta.is_file() {
        return Err(NotepadError::NotText);
    }
    if meta.len() > LIMIT {
        return Err(NotepadError::TooLarge { limit: LIMIT });
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    Read::by_ref(&mut file).take(LIMIT + 1).read_to_end(&mut bytes)?;
    let (text, format, exact) = decode(&bytes)?;
    Ok(NotepadFile { text, format, stamp: stamp(&meta), exact })
}

/// The stamp a file has now; nil when it is gone.
#[uniffi::export]
pub fn notepad_stamp(path: String) -> Option<String> {
    fs::metadata(path).ok().map(|m| stamp(&m))
}

unsafe extern "C" {
    /// macOS' own (libSystem): permissions, ACL and extended attributes from one file to another.
    fn copyfile(from: *const std::ffi::c_char, to: *const std::ffi::c_char, state: *mut std::ffi::c_void, flags: u32) -> i32;
}
/// COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR
const COPYFILE_METADATA: u32 = 1 | 2 | 4;

fn copy_metadata(from: &Path, to: &Path) -> std::io::Result<()> {
    let c = |p: &Path| std::ffi::CString::new(p.as_os_str().as_bytes()).map_err(std::io::Error::other);
    let (from, to) = (c(from)?, c(to)?);
    // SAFETY: two NUL-terminated paths that outlive the call, and no state
    match unsafe { copyfile(from.as_ptr(), to.as_ptr(), std::ptr::null_mut(), COPYFILE_METADATA) } {
        0 => Ok(()),
        _ => Err(std::io::Error::last_os_error()),
    }
}

/// A new file next to `path`, private until it takes its place.
fn sibling(path: &Path) -> std::io::Result<(PathBuf, File)> {
    static N: AtomicU64 = AtomicU64::new(0);
    let dir = path.parent().unwrap_or(Path::new("/"));
    let tmp = dir.join(format!(".deepfiles-{}-{}.tmp", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
    let f = OpenOptions::new().write(true).create_new(true).mode(0o600).open(&tmp)?;
    Ok((tmp, f))
}

fn write_whole(path: &Path, bytes: &[u8], like: Option<&fs::Metadata>) -> std::io::Result<()> {
    let (tmp, mut f) = sibling(path)?;
    let done = (|| {
        f.write_all(bytes)?;
        if let Some(old) = like {
            copy_metadata(path, &tmp)?;
            // the dates came along too: created stays, modified is now
            let times = fs::FileTimes::new().set_modified(std::time::SystemTime::now());
            let times = match old.created() {
                Ok(c) => std::os::macos::fs::FileTimesExt::set_created(times, c),
                Err(_) => times,
            };
            f.set_times(times)?;
        }
        f.sync_all()?;
        fs::rename(&tmp, path)
    })();
    if done.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    done
}

/// Writes `text` to `path` and returns the file's new stamp. `expected`: the stamp the file had
/// when it was read; another one means someone else wrote it, and nothing is written.
#[uniffi::export]
pub fn notepad_save(path: String, text: String, format: NotepadFormat, expected: Option<String>) -> Result<String> {
    // everything that can go wrong with the text comes before the file is touched
    let bytes = encode(&text, &format)?;
    // a symbolic link stays one: the file it names is written
    let path = fs::canonicalize(&path).unwrap_or_else(|_| PathBuf::from(&path));
    let old = match fs::metadata(&path) {
        Ok(m) => Some(m),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    };
    if let (Some(want), Some(m)) = (&expected, &old) && *want != stamp(m) {
        return Err(NotepadError::ChangedOnDisk);
    }
    match &old {
        None => {
            // new files get the usual permissions, not the temporary file's private ones
            let mut f = OpenOptions::new().write(true).create_new(true).open(&path)?;
            f.write_all(&bytes)?;
            f.sync_all()?;
        }
        Some(m) => {
            // replacing would get round a file that may not be written, so ask for it first
            let mut open = OpenOptions::new().write(true).open(&path)?;
            // hard links, and files of another user, would come out as a different file
            let mine = File::open(std::env::temp_dir()).and_then(|d| d.metadata()).is_ok_and(|t| t.uid() == m.uid());
            let replaced = if m.nlink() == 1 && mine { write_whole(&path, &bytes, Some(m)) } else { Err(std::io::ErrorKind::PermissionDenied.into()) };
            match replaced {
                Ok(()) => {}
                // the folder takes no new files: write into the file itself
                Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => {
                    open.write_all(&bytes)?;
                    open.set_len(bytes.len() as u64)?;
                    open.sync_all()?;
                }
                Err(e) => return Err(e.into()),
            }
        }
    }
    Ok(stamp(&fs::metadata(&path)?))
}

/// JSON on lines of its own with two spaces, for the "Format JSON" command. Only the space
/// between the values changes: the order of keys, big numbers and escapes stay as typed.
#[uniffi::export]
pub fn notepad_format_json(text: String) -> Result<String> {
    serde_json::from_str::<serde::de::IgnoredAny>(&text).map_err(|e| NotepadError::BadJson { message: e.to_string() })?;
    let mut out = String::with_capacity(text.len() * 2);
    let mut depth = 0usize;
    let (mut in_string, mut escaped) = (false, false);
    let line = |out: &mut String, depth: usize| {
        out.push('\n');
        out.extend(std::iter::repeat_n("  ", depth));
    };
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        if in_string {
            out.push(c);
            match c {
                _ if escaped => escaped = false,
                '\\' => escaped = true,
                '"' => in_string = false,
                _ => {}
            }
            continue;
        }
        match c {
            ' ' | '\t' | '\n' | '\r' => {}
            '"' => {
                in_string = true;
                out.push(c);
            }
            '{' | '[' => {
                out.push(c);
                while chars.peek().is_some_and(|c| matches!(c, ' ' | '\t' | '\n' | '\r')) {
                    chars.next();
                }
                if let Some(end) = chars.next_if(|c| matches!(c, '}' | ']')) {
                    out.push(end);
                } else {
                    depth += 1;
                    line(&mut out, depth);
                }
            }
            '}' | ']' => {
                depth = depth.saturating_sub(1);
                line(&mut out, depth);
                out.push(c);
            }
            ',' => {
                out.push(c);
                line(&mut out, depth);
            }
            ':' => out.push_str(": "),
            _ => out.push(c),
        }
    }
    if text.ends_with('\n') {
        out.push('\n');
    }
    Ok(out)
}

// ---- the tabs between runs

#[derive(serde::Serialize, serde::Deserialize)]
struct Kept {
    path: Option<String>,
    text: Option<String>,
    encoding: String,
    bom: bool,
    ending: u8,
    stamp: String,
    active: bool,
}

/// Keeps the tabs in `file`, readable by this user only.
#[uniffi::export]
pub fn notepad_keep(file: String, tabs: Vec<NotepadTab>) -> Result<()> {
    let kept: Vec<Kept> = tabs
        .into_iter()
        .map(|t| Kept { path: t.path, text: t.text, encoding: t.format.encoding, bom: t.format.bom, ending: t.format.ending as u8, stamp: t.stamp, active: t.active })
        .collect();
    let bytes = serde_json::to_vec(&kept).map_err(|e| NotepadError::Io { message: e.to_string() })?;
    let file = PathBuf::from(file);
    if let Some(dir) = file.parent() {
        fs::create_dir_all(dir)?;
    }
    // a new private file takes the place of the old one: a crash leaves the one or the other
    Ok(write_whole(&file, &bytes, None)?)
}

/// The tabs kept last. A file that cannot be read is put aside, never written over.
#[uniffi::export]
pub fn notepad_kept(file: String) -> Vec<NotepadTab> {
    let Ok(bytes) = fs::read(&file) else { return Vec::new() };
    let Ok(kept) = serde_json::from_slice::<Vec<Kept>>(&bytes) else {
        let _ = fs::rename(&file, format!("{file}.damaged"));
        return Vec::new();
    };
    kept.into_iter()
        .map(|k| {
            let ending = [LineEnding::Lf, LineEnding::Crlf, LineEnding::Cr, LineEnding::Mixed].get(k.ending as usize).copied().unwrap_or(LineEnding::Lf);
            NotepadTab { path: k.path, text: k.text, format: NotepadFormat { encoding: k.encoding, bom: k.bom, ending }, stamp: k.stamp, active: k.active }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    struct Dir(PathBuf);
    impl Dir {
        fn new(name: &str) -> Dir {
            let d = std::env::temp_dir().join(format!("rf-notepad-{}-{name}", std::process::id()));
            let _ = fs::remove_dir_all(&d);
            fs::create_dir_all(&d).unwrap();
            Dir(d)
        }
        fn file(&self, name: &str, bytes: &[u8]) -> String {
            let p = self.0.join(name);
            fs::write(&p, bytes).unwrap();
            p.display().to_string()
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn utf16(s: &str, le: bool, bom: bool) -> Vec<u8> {
        let mut v: Vec<u16> = if bom { vec![0xFEFF] } else { vec![] };
        v.extend(s.encode_utf16());
        v.into_iter().flat_map(|u| if le { u.to_le_bytes() } else { u.to_be_bytes() }).collect()
    }

    #[test]
    fn unchanged_files_come_back_byte_for_byte() {
        let d = Dir::new("same");
        let turkish = "İstanbul'da güneşli bir gün, şık çocuklar ağaçların gölgesinde oynuyor.\r\n";
        let (w1254, _, bad) = Encoding::for_label(b"windows-1254").unwrap().encode(turkish);
        assert!(!bad);
        let mut late = vec![b'a'; 70 * 1024];
        late.extend_from_slice(b"\n");
        late.extend_from_slice(&w1254);
        let cases: Vec<(&str, Vec<u8>, &str, LineEnding)> = vec![
            ("empty", vec![], "UTF-8", LineEnding::Lf),
            ("lf", "one\ntwo ş 😀\n".into(), "UTF-8", LineEnding::Lf),
            ("no-end", "one\ntwo".into(), "UTF-8", LineEnding::Lf),
            ("crlf", "one\r\ntwo\r\n".into(), "UTF-8", LineEnding::Crlf),
            ("cr", "one\rtwo\r".into(), "UTF-8", LineEnding::Cr),
            ("mixed", "one\r\ntwo\nthree\rfour".into(), "UTF-8", LineEnding::Mixed),
            ("bom", b"\xEF\xBB\xBFone\r\n".to_vec(), "UTF-8", LineEnding::Crlf),
            ("16le", utf16("Name, City\r\nş 😀\r\n", true, true), "UTF-16LE", LineEnding::Crlf),
            ("16be", utf16("Name, City\nş 😀\n", false, true), "UTF-16BE", LineEnding::Lf),
            ("16le-no-bom", utf16("Name, City\r\n", true, false), "UTF-16LE", LineEnding::Crlf),
            ("1254", w1254.to_vec(), "windows-1254", LineEnding::Crlf),
            ("1254-late", late, "windows-1254", LineEnding::Mixed),
            ("json", b"{\"id\": 12345678901234567890}".to_vec(), "UTF-8", LineEnding::Lf),
        ];
        for (name, bytes, enc, ending) in cases {
            let p = d.file(name, &bytes);
            let f = notepad_load(p.clone(), true).unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!((f.format.encoding.as_str(), f.format.ending, f.exact), (enc, ending, true), "{name}");
            notepad_save(p.clone(), f.text, f.format, Some(f.stamp)).unwrap();
            assert!(fs::read(&p).unwrap() == bytes, "{name} changed");
        }
    }

    #[test]
    fn edits_keep_the_files_own_format() {
        let d = Dir::new("edit");
        let p = d.file("a", &utf16("a\r\nb", true, true));
        let f = notepad_load(p.clone(), false).unwrap();
        assert_eq!(f.text, "a\nb");
        notepad_save(p.clone(), "a\nb\nc\r\nd".into(), f.format, Some(f.stamp)).unwrap();
        assert_eq!(fs::read(&p).unwrap(), utf16("a\r\nb\r\nc\r\nd", true, true));
    }

    #[test]
    fn bytes_that_are_no_text_are_told_apart() {
        let d = Dir::new("binary");
        for (n, b) in [("png", &b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0"[..]), ("pdf", b"%PDF-1.7\nhello"), ("zip", b"PK\x03\x04abc")] {
            assert!(matches!(notepad_load(d.file(n, b), false), Err(NotepadError::NotText)), "{n}");
        }
        assert!(matches!(notepad_load(d.0.display().to_string(), false), Err(NotepadError::NotText)));
        let big = d.0.join("big");
        File::create(&big).unwrap().set_len(LIMIT + 1).unwrap();
        assert!(matches!(notepad_load(big.display().to_string(), false), Err(NotepadError::TooLarge { .. })));
        // cut-off UTF-8 still opens, and says that saving would change it
        let broken = d.file("broken", b"\xEF\xBB\xBFabc \xE2\x82 def");
        assert!(!notepad_load(broken, false).unwrap().exact);
    }

    #[test]
    fn nothing_is_written_when_it_should_not_be() {
        let d = Dir::new("refuse");
        let p = d.file("a", b"mine");
        let f = notepad_load(p.clone(), false).unwrap();
        fs::write(&p, "someone else's").unwrap();
        assert!(matches!(notepad_save(p.clone(), "x".into(), f.format.clone(), Some(f.stamp)), Err(NotepadError::ChangedOnDisk)));
        let latin = NotepadFormat { encoding: "windows-1254".into(), ..f.format.clone() };
        match notepad_save(p.clone(), "ok 😀".into(), latin, None) {
            Err(NotepadError::Unencodable { character, .. }) => assert_eq!(character, "😀"),
            r => panic!("{r:?}"),
        }
        fs::set_permissions(&p, fs::Permissions::from_mode(0o444)).unwrap();
        assert!(matches!(notepad_save(p.clone(), "x".into(), f.format, None), Err(NotepadError::Io { .. })));
        assert_eq!(fs::read(&p).unwrap(), b"someone else's");
        assert_eq!(fs::read_dir(&d.0).unwrap().count(), 1, "a temporary file was left");
    }

    #[test]
    fn a_save_keeps_the_file_it_is() {
        let d = Dir::new("keep");
        let p = d.file("run.sh", b"echo 1\n");
        fs::set_permissions(&p, fs::Permissions::from_mode(0o750)).unwrap();
        assert!(std::process::Command::new("/usr/bin/xattr").args(["-w", "com.example.tag", "red", &p]).status().unwrap().success());
        let link = d.0.join("link").display().to_string();
        std::os::unix::fs::symlink(&p, &link).unwrap();
        let before = fs::metadata(&p).unwrap();
        let f = notepad_load(link.clone(), false).unwrap();
        let s = notepad_save(link.clone(), "echo 2\n".into(), f.format.clone(), Some(f.stamp)).unwrap();
        assert!(fs::symlink_metadata(&link).unwrap().is_symlink());
        let after = fs::metadata(&p).unwrap();
        assert_eq!(after.mode() & 0o777, 0o750);
        assert_eq!(after.created().unwrap(), before.created().unwrap());
        assert!(after.modified().unwrap() >= before.modified().unwrap());
        let tag = std::process::Command::new("/usr/bin/xattr").args(["-p", "com.example.tag", &p]).output().unwrap();
        assert_eq!(tag.stdout, b"red\n");
        // the stamp a save gives back is good for the next one
        let hard = d.0.join("hard");
        notepad_save(p.clone(), "echo 3 longer\n".into(), f.format.clone(), Some(s)).unwrap();
        fs::hard_link(&p, &hard).unwrap();
        notepad_save(p.clone(), "echo 4\n".into(), f.format, None).unwrap();
        assert_eq!(fs::read(&hard).unwrap(), b"echo 4\n");
    }

    #[test]
    fn json_changes_only_its_space() {
        let f = |s: &str| notepad_format_json(s.into());
        assert_eq!(f(r#"{"b":1.10,"a":[1,{ }, [] ],"s":"x, {y}: \" [z]"}"#).unwrap(),
            "{\n  \"b\": 1.10,\n  \"a\": [\n    1,\n    {},\n    []\n  ],\n  \"s\": \"x, {y}: \\\" [z]\"\n}");
        assert_eq!(f("12345678901234567890123\n").unwrap(), "12345678901234567890123\n");
        let once = f(r#"[{"a":null}]"#).unwrap();
        assert_eq!(f(&once).unwrap(), once);
        match f("{\"a\":1,}") {
            Err(NotepadError::BadJson { message }) => assert!(message.contains("line 1"), "{message}"),
            r => panic!("{r:?}"),
        }
    }

    #[test]
    fn tabs_are_kept_privately() {
        let d = Dir::new("tabs");
        let p = d.0.join("in/notepad.json").display().to_string();
        assert!(notepad_kept(p.clone()).is_empty());
        let format = NotepadFormat { encoding: "UTF-16LE".into(), bom: true, ending: LineEnding::Mixed };
        let tabs = vec![NotepadTab { path: None, text: Some("a\r\nb ş".into()), format, stamp: String::new(), active: true }];
        notepad_keep(p.clone(), vec![]).unwrap();
        notepad_keep(p.clone(), tabs.clone()).unwrap();
        assert_eq!(notepad_kept(p.clone()), tabs);
        assert_eq!(fs::metadata(&p).unwrap().mode() & 0o777, 0o600);
        fs::write(&p, "{half").unwrap();
        assert!(notepad_kept(p.clone()).is_empty());
        assert_eq!(fs::read(format!("{p}.damaged")).unwrap(), b"{half");
    }
}
