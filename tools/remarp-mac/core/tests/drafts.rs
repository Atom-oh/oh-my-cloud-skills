mod common;

use common::*;
use serde_json::json;
use std::fs;

#[test]
fn v1_edit_preserves_framework_and_customer_logos_without_publishing_notes() {
    let source = manifest().join("../../../tests/fixtures/remarp-v1/basic");
    let folder = temp_dir("v1");
    fs::create_dir(folder.join("assets")).unwrap();
    for path in ["deck.css", "assets/pixel.svg"] {
        fs::copy(source.join(path), folder.join(path)).unwrap();
    }
    let logo = r##"<svg xmlns="http://www.w3.org/2000/svg" width="240" height="64" viewBox="0 0 240 64">
      <rect width="240" height="64" rx="10" fill="#112240"/>
      <circle cx="32" cy="32" r="20" fill="#00e9cb"/>
      <text x="64" y="44" fill="#ffffff" font-size="34" font-family="sans-serif" font-weight="bold">Example</text>
    </svg>"##;
    fs::write(folder.join("assets/logo.svg"), logo).unwrap();
    let page = read(&source.join("index.html")).replace("</head>", r#"<meta name="rp:logo" content="assets/logo.svg"></head>"#);
    let page = page.replace("</head>", "</HEAD>").replacen("</aside>", r#"</aside><aside class="notes">Second note</aside>"#, 1);
    fs::write(folder.join("index.html"), page).unwrap();
    let lib = library("v1");
    let draft = lib.import_path(&folder).unwrap();
    assert_eq!(draft["editable"], true);
    assert!(draft["slides"][0]["notes"].as_str().unwrap().ends_with("\nSecond note"));
    let body = draft["slides"][0]["body"].as_str().unwrap().replace("포맷 소개", "New title");
    fs::remove_dir_all(folder).unwrap();
    let updated = save(&lib, &draft, 0, Some(&body), Some("Private notes"), "22", false).unwrap();
    let reopened = lib.open(updated["id"].as_str().unwrap()).unwrap();
    assert_eq!(reopened["slides"][0]["title"], "New title");
    assert_eq!(reopened["slides"][0]["notes"], "Private notes");
    let page = entry(&reopened);
    assert!(!read(&page).contains("Private notes"));
    assert!(read(&page).contains("font-size:22px!important"));
    let public = page.parent().unwrap();
    assert_eq!(read(&public.join("assets/logo.svg")), logo);
    for file in ["_fw/4.0/remarp.js", "_fw/4.0/theme.css", "assets/pixel.svg", "deck.css"] {
        assert!(public.join(file).is_file(), "{file}");
    }
}

#[test]
fn rebuilt_draft_survives_edits_and_keeps_images() {
    let lib = library("rebuild");
    let image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0RUAAAAASUVORK5CYII=";
    let draft = lib.rebuild(&json!({"title":"Example","pages":[
        {"lines":["Title", "Body"],"images":[image]}, {"lines":["Second", "More"]}
    ]})).unwrap();
    assert_eq!(draft["slides"].as_array().unwrap().len(), 2);
    let saved = save(&lib, &draft, 1, Some("## Edited\n\nDetails"), None, "", false).unwrap();
    let opened = lib.open(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(opened["slides"][1]["title"], "Edited");
    let images = entry(&opened).parent().unwrap().join("images");
    assert_eq!(fs::read_dir(images).unwrap().count(), 1);
}

const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0RUAAAAASUVORK5CYII=";
const GIF: &str = "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7";

/// Every file of a working copy's audience bundle, as text where it is text.
fn public_text(deck: &serde_json::Value) -> String {
    let mut all = String::new();
    let mut stack = vec![entry(deck).parent().unwrap().to_path_buf()];
    while let Some(dir) = stack.pop() {
        for item in fs::read_dir(dir).unwrap().flatten() {
            if item.path().is_dir() {
                stack.push(item.path());
            } else {
                all.push_str(&String::from_utf8_lossy(&fs::read(item.path()).unwrap()));
            }
        }
    }
    all
}

fn working_copies(lib: &remarp_core::library::Library) -> usize {
    fs::read_dir(&lib.root).map_or(0, |dir| dir.flatten().count())
}

#[test]
fn pdf_imports_as_a_v1_page_whose_text_and_notes_stay_private() {
    let lib = library("document-pdf");
    let deck = lib.rebuild(&json!({"title": "Report.pdf", "format": "html", "pages": [
        {"lines": ["Quarterly report", "Revenue grew <b>"], "images": [PNG], "width": 960, "height": 540},
        {"lines": ["Appendix"], "images": [GIF], "width": 960, "height": 540},
        {"lines": [], "images": [PNG], "width": 960, "height": 540},
    ]})).unwrap();
    assert_eq!(deck["kind"], "document-html");
    assert_eq!(deck["editable"], true);
    assert_eq!(deck["origin"], "");
    assert!(!deck["notice"].as_str().unwrap_or("").is_empty(), "the renderer's limits are shown");
    let slides = deck["slides"].as_array().unwrap();
    assert_eq!(slides.len(), 3);
    assert_eq!(slides[0]["document_text"], "Quarterly report\nRevenue grew <b>");
    assert_eq!(slides[1]["document_text"], "Appendix");
    assert!(slides[2].get("document_text").is_none(), "a page without text has none");
    assert!(slides[0]["body"].as_str().unwrap().contains(r#"src="images/"#));
    let public = entry(&deck).parent().unwrap().to_path_buf();
    for file in ["_fw/4.0/remarp.js", "_fw/4.0/theme.css"] {
        assert!(public.join(file).is_file(), "{file}");
    }
    assert_eq!(fs::read_dir(public.join("images")).unwrap().count(), 2);
    assert!(!public_text(&deck).contains("Quarterly report") && !public_text(&deck).contains("Appendix"));

    // Notes and an edit are saved; the page text stays out of the page, the notes and the bundle.
    let body = format!("{}<p>Edited</p>", slides[0]["body"].as_str().unwrap());
    let saved = save(&lib, &deck, 0, Some(&body), Some("Private notes"), "", false).unwrap();
    let reopened = lib.open(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(reopened["kind"], "document-html");
    assert_eq!(reopened["edited"], true);
    assert_eq!(reopened["slides"][0]["notes"], "Private notes");
    assert_eq!(reopened["slides"][0]["document_text"], "Quarterly report\nRevenue grew <b>");
    assert!(read(&entry(&reopened)).contains("Edited"));
    let bundle = public_text(&reopened);
    assert!(!bundle.contains("Private notes") && !bundle.contains("Quarterly report"));
    assert!(reopened["slides"].as_array().unwrap().iter().all(|s| !s["notes"].as_str().unwrap().contains("Appendix")));

    // Once the page image is gone from its slide, its text is dropped for good.
    let replaced = save(&lib, &reopened, 1, Some("<h2>Replaced</h2>"), None, "", false).unwrap();
    assert!(replaced["slides"][1].get("document_text").is_none());
    let again = save(&lib, &replaced, 0, None, Some("More notes"), "", false).unwrap();
    let last = lib.open(again["id"].as_str().unwrap()).unwrap();
    assert_eq!(last["slides"][1]["title"], "Replaced");
    assert!(last["slides"][1].get("document_text").is_none());
    assert_eq!(last["slides"][0]["document_text"], "Quarterly report\nRevenue grew <b>");
    let data = read(&entry(&last).parent().unwrap().parent().unwrap().join("data.json"));
    assert!(!data.contains("Appendix"), "the removed page's text is no longer stored");
}

#[test]
fn pptx_imports_as_a_v1_page_with_private_notes_and_the_original_untouched() {
    let folder = temp_dir("document-pptx");
    let file = folder.join("Deck.pptx");
    let script = r#"
import sys, zipfile
ns = ('xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"')
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("ppt/presentation.xml", f'<p:presentation {ns}><p:sldIdLst><p:sldId r:id="a"/></p:sldIdLst>'
               '<p:sldSz cx="12192000" cy="6858000"/></p:presentation>')
    z.writestr("ppt/_rels/presentation.xml.rels", '<rels><r Id="a" Target="slides/slide1.xml"/></rels>')
    z.writestr("ppt/slides/slide1.xml", f'<p:sld {ns}><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/>'
               '<a:ext cx="12192000" cy="1371600"/></a:xfrm></p:spPr><p:txBody><a:p><a:r><a:t>Visible title</a:t>'
               '</a:r></a:p></p:txBody></p:sp><p:pic><p:blipFill><a:blip r:embed="v"/></p:blipFill><p:spPr><a:xfrm>'
               '<a:off x="0" y="0"/><a:ext cx="635000" cy="635000"/></a:xfrm></p:spPr></p:pic></p:spTree></p:cSld></p:sld>')
    z.writestr("ppt/media/v.svg", '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9" onload="alert(1)">'
               '<script>alert(2)</script><linearGradient id="g"/><path d="M0 0L9 9" fill="url(#g)"/></svg>')
    z.writestr("ppt/slides/_rels/slide1.xml.rels", '<rels><r Id="n" Target="../notesSlides/n.xml"/>'
               '<r Id="v" Target="../media/v.svg"/></rels>')
    z.writestr("ppt/notesSlides/n.xml", '<notes><sp><ph type="body"/><p><t>Speaker only</t></p></sp></notes>')
"#;
    let made = std::process::Command::new("python3").args(["-c", script, file.to_str().unwrap()]).status().unwrap();
    assert!(made.success());
    let original = fs::read(&file).unwrap();
    let lib = library("document-pptx");
    let deck = lib.rebuild(&json!({"title": "Deck.pptx", "format": "html", "pptx": file.to_string_lossy()})).unwrap();
    assert_eq!(deck["kind"], "document-html");
    assert_eq!(deck["slides"][0]["notes"], "Speaker only");
    assert!(deck["slides"][0]["body"].as_str().unwrap().contains("Visible title"));
    assert!(deck["slides"][0].get("document_text").is_none(), "a PPTX shows its own text");
    assert!(!public_text(&deck).contains("Speaker only"));
    assert!(read(&entry(&deck)).contains("Visible title"));
    // An SVG picture is stored filtered, and its own `url(#…)` is not taken for a missing file.
    let images = entry(&deck).parent().unwrap().join("images");
    let picture = fs::read_dir(&images).unwrap().next().unwrap().unwrap().path();
    assert_eq!(picture.extension().unwrap(), "svg");
    assert!(read(&picture).contains("url(#g)") && !read(&picture).contains("alert"));
    let saved = save(&lib, &deck, 0, None, Some("Changed notes"), "", false).unwrap();
    let reopened = lib.open(saved["id"].as_str().unwrap()).unwrap();
    assert_eq!(reopened["slides"][0]["notes"], "Changed notes");
    assert!(!public_text(&reopened).contains("Changed notes") && !public_text(&reopened).contains("Speaker only"));
    assert_eq!(fs::read(&file).unwrap(), original, "the PPTX is only read");
}

#[test]
fn a_failed_document_import_leaves_no_working_copy() {
    let lib = library("document-fail");
    // The renderer refuses a PDF page without its image.
    assert!(lib.rebuild(&json!({"title": "Bad.pdf", "format": "html", "pages": [{"lines": ["x"], "images": []}]})).is_err());
    assert!(lib.rebuild(&json!({"title": "Bad.pdf", "format": "rtf", "pages": []})).is_err());
    assert_eq!(working_copies(&lib), 0);

    // A reply that fails after the folder exists (an image the page names but does not carry,
    // an asset outside images/) is refused, and the folder goes with it.
    let tools = temp_dir("document-fake");
    let page = read(&manifest().join("../../../tests/fixtures/remarp-v1/basic/index.html"))
        .replace(r#"<link rel="stylesheet" href="deck.css">"#, "").replace("assets/pixel.svg", "images/missing.png");
    // The stand-in renderer prints a reply file as it is, so the reply needs no quoting.
    for (name, assets, expected) in [
        ("missing", json!({}), "리소스를 찾을 수 없습니다: images/missing.png"),
        ("outside", json!({"deck.css": "Ym9keXt9"}), "허용되지 않는 문서 리소스: deck.css"),
        ("traversal", json!({"images/../x.png": PNG}), "허용되지 않는 문서 리소스: images/../x.png"),
    ] {
        let reply = tools.join(format!("{name}.json"));
        fs::write(&reply, json!({"html": page, "slides": [], "title": "t", "assets": assets, "notice": ""}).to_string()).unwrap();
        let fake = tools.join(format!("{name}.py"));
        fs::write(&fake, "import sys\nsys.stdin.read()\nsys.stdout.write(open(sys.argv[0][:-3] + '.json', encoding='utf-8').read())\n").unwrap();
        let lib = remarp_core::library::Library::new(tools.join(format!("library-{name}")), fake);
        fs::create_dir_all(&lib.root).unwrap();
        let error = lib.rebuild(&json!({"title": "Fake.pdf", "format": "html", "pages": []})).unwrap_err();
        // "missing" fails only after its folder was made, in the resource check of the commit.
        assert!(error.contains(expected), "{name}: {error}");
        assert_eq!(working_copies(&lib), 0, "{name}: {error}");
    }
}

#[test]
fn markdown_drafts_remain_the_default_and_an_explicit_format() {
    let lib = library("document-markdown");
    for request in [json!({"title": "Old", "pages": [{"lines": ["Title", "Body"]}]}),
                    json!({"title": "Old", "format": "markdown", "pages": [{"lines": ["Title", "Body"]}]})] {
        let draft = lib.rebuild(&request).unwrap();
        assert_eq!(draft["kind"], "");
        assert_eq!(draft["slides"][0]["file"], "draft.remarp.md");
        assert!(draft["slides"][0]["body"].as_str().unwrap().starts_with("## Title"));
    }
}
