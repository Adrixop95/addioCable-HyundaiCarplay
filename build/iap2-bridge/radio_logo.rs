// radio_logo.rs - the station logos the car has, for CarPlay's Radio app (#147).
//
// Read only, from the car itself; none of them is in this repository. AppEURadio names the picture of the station it
// plays (radio.rs, App): /app/share/images/new_gui/euradiodb/<stationLogoId>.png, or a PNG it got over DAB. For the
// other stations the number comes from its database (SQLite), table
//   serviceDataTable (linkingId INTEGER PRIMARY KEY, serviceName_Short, serviceName_Long, stationLogoId).
// How linkingId is made of the PI is not known, so it is worked out from stations whose picture is known already.
// Without that, a station is found by its name.
//
// The head unit keeps most pictures compressed: x.png.astc.header (16 B, the usual ASTC header) and x.png.astc.lz4
// (15 B "\tLZ_ENJOYTOOLS\t", size as u64, one LZ4 block) or x.png.astc.

use std::collections::{BTreeMap, HashMap};

const FILE_MAX: u64 = 512 * 1024;
/// What is sent to the phone for one station
const PNG_MAX: usize = 96 * 1024;
const SIDE_MAX: usize = 512;
const DB_MAX: u64 = 32 << 20;
const PNG: &[u8] = b"\x89PNG\r\n\x1a\n";
const LZ4_MARK: &[u8] = b"\tLZ_ENJOYTOOLS\t";
pub const DIR: &str = "/app/share/images/new_gui/euradiodb";
pub const DB_DIR: &str = "/app/share/AppEURadio/StationLogo";

fn file(path: &str, max: u64) -> Option<Vec<u8>> {
    let m = std::fs::metadata(path).ok()?;
    if !m.is_file() || m.len() > max { None } else { std::fs::read(path).ok() }
}

/// The picture `path` (a name ending in .png) as a PNG
pub fn load(path: &str) -> Option<Vec<u8>> {
    if !path.starts_with('/') || path.contains("/../") {
        return None;
    }
    if let Some(b) = file(path, PNG_MAX as u64).filter(|b| b.starts_with(PNG)) {
        return Some(b);
    }
    let mut head = file(&format!("{path}.astc.header"), 4096).unwrap_or_default();
    let body = match file(&format!("{path}.astc.lz4"), FILE_MAX) {
        Some(b) => {
            let b = b.strip_prefix(LZ4_MARK)?;
            let size = u64::from_le_bytes(b.get(..8)?.try_into().ok()?);
            lz4(&b[8..], usize::try_from(size).ok().filter(|n| *n <= SIDE_MAX * SIDE_MAX * 4)?)?
        }
        None => file(&format!("{path}.astc"), FILE_MAX)?,
    };
    // the header in its own file, or still in front
    let data = if is_astc(&head) {
        body.as_slice()
    } else {
        head = body.get(..16)?.to_vec();
        &body[16..]
    };
    astc(&head, data)
}

fn is_astc(h: &[u8]) -> bool {
    h.len() >= 16 && h[..4] == [0x13, 0xab, 0xa1, 0x5c]
}

fn astc(h: &[u8], data: &[u8]) -> Option<Vec<u8>> {
    if !is_astc(h) || h[6] != 1 {
        return None;
    }
    let u24 = |at: usize| usize::from(h[at]) | usize::from(h[at + 1]) << 8 | usize::from(h[at + 2]) << 16;
    let (w, ht) = (u24(7), u24(10));
    let block = astc_decode::Footprint::new(u32::from(h[4]), u32::from(h[5]));
    let sizes = [(4, 4), (5, 4), (5, 5), (6, 5), (6, 6), (8, 5), (8, 6), (8, 8), (10, 5), (10, 6), (10, 8), (10, 10), (12, 10), (12, 12)];
    if !sizes.contains(&(h[4], h[5])) || !(1..=SIDE_MAX).contains(&w) || !(1..=SIDE_MAX).contains(&ht) {
        return None;
    }
    if data.len() < w.div_ceil(h[4].into()) * ht.div_ceil(h[5].into()) * 16 {
        return None;
    }
    let mut rgba = vec![0u8; w * ht * 4];
    astc_decode::astc_decode(data, w as u32, ht as u32, block, |x, y, px| {
        let at = (y as usize * w + x as usize) * 4;
        if let Some(to) = rgba.get_mut(at..at + 4) {
            to.copy_from_slice(&px);
        }
    })
    .ok()?;
    let png = png(&rgba, w, ht);
    (png.len() <= PNG_MAX).then_some(png)
}

/// One LZ4 block of `size` bytes
fn lz4(p: &[u8], size: usize) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(size);
    let mut at = 0;
    let more = |at: &mut usize, n: usize| -> Option<usize> {
        let mut n = n;
        if n == 15 {
            loop {
                let b = *p.get(*at)?;
                *at += 1;
                n += usize::from(b);
                if b != 255 {
                    break;
                }
            }
        }
        Some(n)
    };
    while at < p.len() {
        let token = p[at];
        at += 1;
        let n = more(&mut at, usize::from(token >> 4))?;
        out.extend_from_slice(p.get(at..at.checked_add(n)?)?);
        at += n;
        if at >= p.len() {
            break;
        }
        let back = usize::from(u16::from_le_bytes([p[at], *p.get(at + 1)?]));
        at += 2;
        let n = more(&mut at, usize::from(token & 15))? + 4;
        if back == 0 || back > out.len() || out.len() + n > size {
            return None;
        }
        for _ in 0..n {
            out.push(out[out.len() - back]);
        }
    }
    (out.len() == size).then_some(out)
}

fn png(rgba: &[u8], w: usize, h: usize) -> Vec<u8> {
    fn crc(parts: [&[u8]; 2]) -> u32 {
        let mut c = !0u32;
        for b in parts.into_iter().flatten() {
            c ^= u32::from(*b);
            for _ in 0..8 {
                c = if c & 1 == 1 { c >> 1 ^ 0xedb8_8320 } else { c >> 1 };
            }
        }
        !c
    }
    let mut raw = Vec::with_capacity(rgba.len() + h);
    for line in rgba.chunks(w * 4) {
        raw.push(0);
        raw.extend(line);
    }
    let mut out = PNG.to_vec();
    let mut chunk = |kind: &[u8], data: &[u8]| {
        out.extend((data.len() as u32).to_be_bytes());
        out.extend(kind);
        out.extend(data);
        out.extend(crc([kind, data]).to_be_bytes());
    };
    let mut head = Vec::new();
    head.extend((w as u32).to_be_bytes());
    head.extend((h as u32).to_be_bytes());
    head.extend([8, 6, 0, 0, 0]);
    chunk(b"IHDR", &head);
    chunk(b"IDAT", &miniz_oxide::deflate::compress_to_vec_zlib(&raw, 6));
    chunk(b"IEND", &[]);
    out
}

// ---- the database

#[derive(Debug, PartialEq)]
enum Cell<'a> {
    None,
    Int(i64),
    Text(&'a [u8]),
}

struct Db<'a> {
    b: &'a [u8],
    page: usize,
    usable: usize,
}

fn varint(p: &[u8], at: &mut usize) -> Option<u64> {
    let mut v = 0u64;
    for i in 0..9 {
        let b = *p.get(*at)?;
        *at += 1;
        if i == 8 {
            return Some(v << 8 | u64::from(b));
        }
        v = v << 7 | u64::from(b & 0x7f);
        if b & 0x80 == 0 {
            return Some(v);
        }
    }
    None
}

impl<'a> Db<'a> {
    fn new(b: &'a [u8]) -> Option<Self> {
        if !b.starts_with(b"SQLite format 3\0") || b.len() < 512 {
            return None;
        }
        let page = match u16::from_be_bytes([b[16], b[17]]) {
            1 => 65536,
            n => usize::from(n),
        };
        let usable = page.checked_sub(b[20].into())?;
        (page.is_power_of_two() && page >= 512 && usable >= 480).then_some(Self { b, page, usable })
    }

    fn cells(p: &'a [u8]) -> Option<Vec<Cell<'a>>> {
        let mut at = 0;
        let head = usize::try_from(varint(p, &mut at)?).ok()?;
        let mut data = head;
        let mut out = Vec::new();
        while at < head {
            let kind = varint(p, &mut at)?;
            let len = match kind {
                0 | 8 | 9 => 0,
                1..=4 => kind as usize,
                5 => 6,
                6 | 7 => 8,
                n => usize::try_from(n.checked_sub(12)? / 2).ok()?,
            };
            let v = p.get(data..data.checked_add(len)?)?;
            data += len;
            out.push(match kind {
                1..=6 => {
                    let first = if v[0] & 0x80 != 0 { -1i64 } else { 0 };
                    Cell::Int(v.iter().fold(first, |n, b| n << 8 | i64::from(*b)))
                }
                8 | 9 => Cell::Int(kind as i64 - 8),
                n if n >= 13 && n % 2 == 1 => Cell::Text(v),
                _ => Cell::None,
            });
        }
        Some(out)
    }

    /// Every row of the table that starts at page `root`. Rows that do not fit a page are left out.
    fn rows(&self, root: usize, f: &mut dyn FnMut(i64, &[Cell<'a>])) {
        let mut todo = vec![root];
        let mut left = self.b.len() / self.page + 1; // a damaged file must not lead in circles
        while let Some(n) = todo.pop() {
            if left == 0 {
                return;
            }
            left -= 1;
            let Some(p) = n.checked_sub(1).and_then(|n| self.b.get(n * self.page..(n + 1) * self.page)) else { continue };
            let h = if n == 1 { 100 } else { 0 };
            let u16_at = |at: usize| p.get(at..at + 2).map_or(0, |b| usize::from(u16::from_be_bytes([b[0], b[1]])));
            let u32_at = |at: usize| p.get(at..at + 4).map_or(0, |b| u32::from_be_bytes([b[0], b[1], b[2], b[3]]) as usize);
            let count = u16_at(h + 3);
            match p[h] {
                0x05 => {
                    todo.push(u32_at(h + 8));
                    todo.extend((0..count).map(|i| u32_at(u16_at(h + 12 + 2 * i))));
                }
                0x0d => {
                    for i in 0..count {
                        let mut at = u16_at(h + 8 + 2 * i);
                        let (Some(len), Some(id)) = (varint(p, &mut at), varint(p, &mut at)) else { continue };
                        if len as usize > self.usable - 35 {
                            continue;
                        }
                        if let Some(c) = p.get(at..at + len as usize).and_then(Self::cells) {
                            f(id as i64, &c);
                        }
                    }
                }
                _ => {}
            }
        }
    }

    /// The first page of a table and the places of these columns
    fn table(&self, name: &str, columns: [&str; 4]) -> Option<(usize, [usize; 4])> {
        let mut found = None;
        self.rows(1, &mut |_, c| {
            if let [Cell::Text(b"table"), Cell::Text(n), _, Cell::Int(root), Cell::Text(sql)] = c
                && *n == name.as_bytes()
            {
                let sql = String::from_utf8_lossy(sql);
                let list: Vec<&str> = sql
                    .split_once('(')
                    .map_or("", |(_, r)| r)
                    .split(',')
                    .map(|c| c.split_whitespace().next().unwrap_or("").trim_matches(['[', ']', '"', '`']))
                    .collect();
                let at = columns.map(|c| list.iter().position(|l| l.eq_ignore_ascii_case(c)));
                if let [Some(a), Some(b), Some(c), Some(d)] = at {
                    found = Some((*root as usize, [a, b, c, d]));
                }
            }
        });
        found
    }
}

/// Only letters and digits count: "> TEST <" is "Test"
fn plain(s: &str) -> String {
    s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_uppercase).collect()
}

/// Words that many stations send as a part of their name
fn says_nothing(name: &str) -> bool {
    name.chars().count() < 4
        || name.chars().all(|c| c.is_ascii_digit())
        || ["RADIO", "MUSIC", "NEWS", "POLSKIE", "POLSKA", "MUZYKA", "MUZYCZNA"].contains(&name)
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Search {
    /// PI and the names it sends
    pub wanted: Vec<(u16, Vec<String>)>,
    /// PI and the number of its picture
    pub known: Vec<(u16, i64)>,
}

/// The number of the picture and the full name for the wanted stations
fn search(b: &[u8], s: &Search) -> Option<HashMap<u16, (i64, String)>> {
    let db = Db::new(b)?;
    let (root, [link, short, long, logo]) =
        db.table("serviceDataTable", ["linkingId", "serviceName_Short", "serviceName_Long", "stationLogoId"])?;
    let each = |f: &mut dyn FnMut(i64, String, String, i64)| {
        db.rows(root, &mut |id, c| {
            let text = |at: usize| match c.get(at) {
                Some(Cell::Text(t)) => String::from_utf8_lossy(t).trim().to_string(),
                _ => String::new(),
            };
            // an INTEGER PRIMARY KEY is kept as the row number
            let key = match c.get(link) {
                Some(Cell::Int(n)) => *n,
                _ => id,
            };
            if let Some(Cell::Int(n)) = c.get(logo) {
                f(key, text(short), text(long), *n);
            }
        });
    };

    let names: Vec<(u16, Vec<String>)> = s
        .wanted
        .iter()
        .map(|(pi, n)| (*pi, n.iter().map(|n| plain(n)).filter(|n| !says_nothing(n)).collect()))
        .collect();
    let mut by_name: HashMap<u16, BTreeMap<i64, (u32, String)>> = HashMap::new();
    let mut rule: HashMap<(u32, i64), Vec<u16>> = HashMap::new();
    each(&mut |key, short, long, logo| {
        for (pi, _) in s.known.iter().filter(|(_, l)| *l == logo) {
            for shift in 0..=32 {
                let v = rule.entry((shift, key - (i64::from(*pi) << shift))).or_default();
                if !v.contains(pi) {
                    v.push(*pi);
                }
            }
        }
        let (a, b) = (plain(&short), plain(&long));
        for (pi, _) in names.iter().filter(|(_, n)| n.iter().any(|n| *n == a || *n == b)) {
            let e = by_name.entry(*pi).or_default().entry(logo).or_insert((0, if long.is_empty() { short.clone() } else { long.clone() }));
            e.0 += 1;
        }
    });

    let mut out = HashMap::new();
    // the same rule for at least two stations, and no other rule for as many
    let most = rule.values().map(Vec::len).max().unwrap_or(0);
    let mut best = rule.iter().filter(|(_, v)| v.len() == most);
    if most >= 2
        && let (Some((&(shift, base), _)), None) = (best.next(), best.next())
    {
        each(&mut |key, short, long, logo| {
            for (pi, _) in s.wanted.iter().filter(|(pi, _)| key == base + (i64::from(*pi) << shift)) {
                out.insert(*pi, (logo, if long.is_empty() { short.clone() } else { long.clone() }));
            }
        });
    }
    for (pi, logos) in by_name {
        let all: u32 = logos.values().map(|(n, _)| n).sum();
        // one name, many pictures: then it is not clear which
        if !out.contains_key(&pi)
            && let Some((logo, (_, name))) = logos.into_iter().find(|(_, (n, _))| n * 3 >= all * 2)
        {
            out.insert(pi, (logo, name));
        }
    }
    Some(out)
}

/// Look the stations up in the car's database
pub fn find(dir: &str, s: &Search) -> Result<HashMap<u16, (i64, String)>, String> {
    let path = std::fs::read_dir(dir)
        .map_err(|e| format!("{dir}: {e}"))?
        .flatten()
        .map(|e| e.path())
        .find(|p| p.extension().is_some_and(|e| e == "db"))
        .ok_or("no database")?;
    let b = file(&path.to_string_lossy(), DB_MAX).ok_or("the database cannot be read")?;
    search(&b, s).ok_or_else(|| "the database has another layout".into())
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// Blocks of one colour ("void extent")
    fn one_colour(w: usize, h: usize) -> (Vec<u8>, Vec<u8>) {
        let mut head = vec![0x13, 0xab, 0xa1, 0x5c, 6, 6, 1];
        for n in [w, h, 1] {
            head.extend(&(n as u32).to_le_bytes()[..3]);
        }
        let mut block = vec![0xfc, 0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff];
        for c in [0xffffu16, 0x8080, 0, 0xffff] {
            block.extend(c.to_le_bytes());
        }
        (head, block.repeat(w.div_ceil(6) * h.div_ceil(6)))
    }

    /// literals only
    fn pack(data: &[u8]) -> Vec<u8> {
        let mut p = LZ4_MARK.to_vec();
        p.extend((data.len() as u64).to_le_bytes());
        p.push(0xf0);
        let mut left = data.len() - 15;
        while left >= 255 {
            p.push(255);
            left -= 255;
        }
        p.push(left as u8);
        p.extend(data);
        p
    }

    #[test]
    fn unpacks_a_block() {
        // "abcd", then 12 bytes from 4 back, then "xyz12"
        let p = [0x48, b'a', b'b', b'c', b'd', 4, 0, 0x50, b'x', b'y', b'z', b'1', b'2'];
        assert_eq!(lz4(&p, 21).as_deref(), Some(&b"abcdabcdabcdabcdxyz12"[..]));
        for n in 0..p.len() {
            assert!(lz4(&p[..n], 21).is_none());
        }
        assert!(lz4(&[0x08, 9, 0], 12).is_none(), "from before the start");
    }

    #[test]
    fn pictures_in_each_form() {
        let d = std::env::temp_dir().join(format!("logo-forms.{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        let p = |n: &str| d.join(n).to_str().unwrap().to_string();
        let (head, data) = one_colour(150, 100);
        std::fs::write(p("1.png.astc.header"), &head).unwrap();
        std::fs::write(p("1.png.astc.lz4"), pack(&data)).unwrap();
        std::fs::write(p("2.png.astc"), [head.clone(), data.clone()].concat()).unwrap();
        std::fs::write(p("3.png.astc.header"), &head).unwrap();
        std::fs::write(p("3.png.astc.lz4"), pack(&data[..160])).unwrap();
        let a = load(&p("1.png")).expect("header and lz4");
        assert!(a.starts_with(PNG) && a[16..24] == [0, 0, 0, 150, 0, 0, 0, 100]);
        assert_eq!(load(&p("2.png")), Some(a.clone()));
        assert!(load(&p("3.png")).is_none(), "too short");
        std::fs::write(p("4.png"), &a).unwrap();
        assert_eq!(load(&p("4.png")), Some(a));
        assert!(load(&p("5.png")).is_none() && load("x.png").is_none() && load("/a/../b.png").is_none());
        std::fs::remove_dir_all(&d).unwrap();
    }

    /// A small database made with sqlite3: made-up stations "Test <n>", PI 1a00 + n, picture 10000 + n
    const SMALL: &[u8] = include_bytes!("radio_logo_test.db");

    #[test]
    fn stations_in_the_database() {
        let names = |n: &[&str]| n.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let mut s = Search {
            wanted: vec![
                (0x1a05, names(&["> TEST 5 <"])),
                (0x1a06, names(&["RADIO", "ON AIR"])),
                (0x1a07, names(&["TWICE"])),
                (0x1a08, names(&["nowhere"])),
            ],
            known: vec![],
        };
        let r = search(SMALL, &s).unwrap();
        assert_eq!(r.len(), 1, "{r:?}");
        assert_eq!(r[&0x1a05], (10_005, "Test 5".into()));
        // two known pictures give the rule for all the others
        s.known = vec![(0x1a01, 10_001)];
        assert_eq!(search(SMALL, &s).unwrap().len(), 1, "one is not enough");
        s.known.push((0x1b00, 10_256));
        let r = search(SMALL, &s).unwrap();
        assert_eq!((r[&0x1a06].0, r[&0x1a07].0), (10_006, 10_007));
        assert!(!r.contains_key(&0x2a08));
    }

    #[test]
    fn a_damaged_database_does_no_harm() {
        let s = Search { wanted: vec![(0x1a05, vec!["TEST 5".into()])], known: vec![(0x1a01, 10_001)] };
        assert!(search(b"no database", &s).is_none());
        for n in (0..SMALL.len()).step_by(97) {
            let _ = search(&SMALL[..n], &s);
            let mut b = SMALL.to_vec();
            for k in 0..24 {
                let at = (n + k * 1009) % b.len();
                b[at] ^= 0xff;
            }
            let _ = search(&b, &s);
        }
    }
}
