const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

const source = path => fs.readFileSync(path, "utf8");
const tick = () => new Promise(resolve => setImmediate(resolve));

test("only the YouTube home page exports recommendation links", () => {
    const link = (href, innerText) => ({
        href, innerText, getClientRects: () => [{}], closest: () => null, getAttribute: () => null
    });
    const document = {
        location: { href: "https://www.youtube.com/" },
        querySelectorAll: () => [
            link("/watch?v=a_B-c9d8e7F", "A video"),
            link("/watch?v=a_B-c9d8e7F", "Duplicate"),
            link("https://other.example/watch?v=other000000", "External")
        ]
    };
    const context = { URL, document };
    vm.runInNewContext(source("YatteeShareExtension/YouTubePage.js"), context);
    const read = () => {
        let result;
        context.ExtensionPreprocessingJS.run({ completionFunction: data => { result = data; } });
        return result;
    };
    assert.equal(read().rows.length, 1);
    assert.equal(read().rows[0].title, "A video");
    document.location.href += "watch?v=a_B-c9d8e7F";
    assert.equal(read().url, document.location.href);
    document.location.href = "https://accounts.google.com/";
    assert.deepEqual(Object.keys(read()), []);
});

function element(wrapEnglish = false) {
    const classes = new Set();
    return {
        children: [], style: {}, isConnected: true, remove() {},
        append(child) { child.parent = this; this.children.push(child); },
        getBoundingClientRect() {
            const index = this.parent?.children.indexOf(this);
            const top = index === 1 ? (wrapEnglish ? 52 : 26) : 0;
            return {left: 0, top, width: 120, height: wrapEnglish && index === 0 ? 52 : 26};
        },
        getClientRects() {
            const top = this.parent.getBoundingClientRect().top;
            const widths = this.textContent === "Hello" ? (wrapEnglish ? [110, 40] : [110]) : [70];
            return widths.map((width, i) => ({left: (120 - width) / 2, right: (120 + width) / 2, top: top + i * 26, width}));
        },
        classList: { add: name => classes.add(name), remove: name => classes.delete(name), contains: name => classes.has(name) }
    };
}

async function watchWithTranslation(status, { translatedOnEntry = false, hasChinese = true, background = "perLine", wrapEnglish = false } = {}) {
    const id = "a_B-c9d8e7F";
    const captionURL = "https://www.youtube.com/api/timedtext?v=" + id + "&lang=en";
    const player = element();
    player.clientWidth = 900;
    const video = { currentTime: 1, closest: () => player };
    const document = {
        head: element(), createElement: () => element(wrapEnglish), addEventListener() {},
        getElementById: id => id === "movie_player" ? player : null, querySelector: () => video
    };
    const notices = [];
    const window = {
        addEventListener() {},
        webkit: { messageHandlers: { captionStatus: { postMessage: value => notices.push(value) } } },
        async fetch(url) {
            const translated = new URL(url).searchParams.has("tlang");
            const body = { events: [{ tStartMs: 0, dDurationMs: 3000, segs: [{ utf8: translated ? "你好" : "Hello" }] }] };
            const response = { status: translated ? status : 200, text: async () => JSON.stringify(body) };
            return { ...response, clone: () => response };
        }
    };
    window.top = window;
    const english = { languageCode: "en" };
    const selections = [];
    let currentTrack = translatedOnEntry ? { ...english, translationLanguage: { languageCode: "zh-Hans" } } : english;
    player.isSubtitlesOn = () => true;
    player.getOption = (_, key) => ({ track: currentTrack, tracklist: [english], translationLanguages: hasChinese ? [{ languageCode: "zh-Hans" }] : [] })[key];
    player.setOption = (_, key, track) => {
        selections.push(track);
        currentTrack = track;
        window.fetch(track.translationLanguage ? captionURL + "&tlang=zh-Hans" : captionURL);
    };
    let advance;
    vm.runInNewContext(source("Yattee/Views/Player/YouTubeWebCaptions.js").replace("__YATTEE_BACKGROUND__", background), {
        window, document, URL, Request, XMLHttpRequest: class { open() {} },
        location: new URL("https://www.youtube.com/watch?v=" + id), setInterval: fn => { advance = fn; }
    });
    await window.fetch(translatedOnEntry ? captionURL + "&tlang=zh-Hans" : captionURL);
    const nativeHiddenOnFirstRequest = player.classList.contains("yattee-bilingual-active");
    await tick();
    advance();
    await tick();
    advance();
    return { player, notices, selections, advance, nativeHiddenOnFirstRequest };
}

test("native YouTube track selection supplies the two timed lines", async () => {
    const { player, selections, advance, nativeHiddenOnFirstRequest } = await watchWithTranslation(200);
    assert.equal(nativeHiddenOnFirstRequest, true);
    assert.equal(selections[0].translationLanguage.languageCode, "zh-Hans");
    const [english, chinese] = player.children.at(-1).children.map(line => line.children[0]);
    assert.match(english.style.cssText, /padding:0 .25em/);
    const panel = player.children.at(-1);
    assert.equal(panel.style.textAlign, "center");
    assert.match(panel.children[2].style.cssText, /rgba\(8,8,8,.75\)/);
    assert.equal(panel.children[2].style.clipPath, "polygon(5px 0px,115px 0px,115px 26px,95px 26px,95px 52px,25px 52px,25px 26px,5px 26px)");
    assert.equal(english.textContent, "Hello");
    assert.equal(english.style.color, "#ffff00");
    assert.equal(chinese.textContent, "你好");
    assert.equal(chinese.style.color, "#ffffff");
    player.isSubtitlesOn = () => false;
    advance();
    assert.equal(player.children.at(-1).hidden, true);
    player.isSubtitlesOn = () => true;
    advance();
    assert.equal(player.children.at(-1).hidden, false);
});

test("wrapped English and Chinese form a gapless long-short-long silhouette", async () => {
    const { player } = await watchWithTranslation(200, { wrapEnglish: true });
    const shape = player.children.at(-1).children[2].style.clipPath;
    assert.equal(shape, "polygon(5px 0px,115px 0px,115px 26px,80px 26px,80px 52px,95px 52px,95px 78px,25px 78px,25px 52px,40px 52px,40px 26px,5px 26px)");
});

test("web playback honors shared and outline backgrounds", async () => {
    const shared = (await watchWithTranslation(200, { background: "sharedPanel" })).player.children.at(-1);
    assert.equal(shared.style.background, "rgba(16,16,16,.76)");
    const outline = (await watchWithTranslation(200, { background: "outline" })).player.children.at(-1);
    assert.equal(outline.style.background, undefined);
    assert.match(outline.children[0].children[0].style.webkitTextStroke, /#101010/);
});

test("English-only playback keeps its native first cue", async () => {
    const result = await watchWithTranslation(200, { hasChinese: false });
    assert.equal(result.nativeHiddenOnFirstRequest, false);
    assert.equal(result.player.classList.contains("yattee-bilingual-active"), false);
    assert.equal(result.selections.length, 0);
});

test("a real player refusal restores English without retrying the translation", async () => {
    const { player, notices, selections } = await watchWithTranslation(429);
    assert.equal(player.classList.contains("yattee-bilingual-active"), false);
    assert.deepEqual(notices, ["limited"]);
    assert.equal(selections.length, 2);
    assert.equal(selections[1].languageCode, "en");
    assert.equal(selections[1].translationLanguage, undefined);
});

test("a page that opens with YouTube auto-translate selected obtains the original English too", async () => {
    const { player, selections } = await watchWithTranslation(200, { translatedOnEntry: true });
    assert.equal(selections.length, 1);
    assert.equal(selections[0].languageCode, "en");
    assert.equal(selections[0].translationLanguage, undefined);
    assert.deepEqual(player.children.at(-1).children.slice(0, 2).map(line => line.children[0].textContent), ["Hello", "你好"]);
});

test("a declined translation on entry restores the source track", async () => {
    const { notices, selections } = await watchWithTranslation(429, { translatedOnEntry: true });
    assert.deepEqual(notices, ["limited"]);
    assert.equal(selections.length, 1);
    assert.equal(selections[0].languageCode, "en");
    assert.equal(selections[0].translationLanguage, undefined);
});

test("automatic recommendations require an authenticated YouTube Home and visible, distinct cards", () => {
    const loc = new URL("https://www.youtube.com/");
    const anchor = (href, innerText, promoted = false) => ({
        href, innerText, getAttribute: () => null, getClientRects: () => [1], closest: () => promoted
    });
    let loggedIn;
    const context = { URL, location: loc, window: { ytcfg: { get: () => loggedIn } },
        document: { querySelectorAll: () => [
            anchor("/watch?v=a_B-c9d8e7F", "Signed-in card"),
            anchor("/watch?v=a_B-c9d8e7F", "Duplicate"),
            anchor("/watch?v=ad000000000", "Sponsored", true),
            anchor("https://example.org/watch?v=a_B-c9d8e7F", "Foreign host")
        ] } };
    const read = () => vm.runInNewContext(source("Yattee/Views/Home/SignedInRecommendations.js"), context);
    assert.equal(read(), undefined);
    loggedIn = false;
    assert.equal(read(), "signed-out");
    loggedIn = true;
    assert.deepEqual(JSON.parse(read()), [{id: "a_B-c9d8e7F", title: "Signed-in card"}]);
    loc.pathname = "/watch";
    assert.equal(read(), undefined);
});

test("Safari playlist selection keeps scrolled-into-view cards in the shared snapshot", () => {
    let viewportStart = 0;
    const links = Array.from({ length: 650 }, (_, i) => ({
        href: "/watch?v=" + String(i).padStart(11, "0"),
        innerText: "Video " + i,
        getClientRects: () => [{}],
        getBoundingClientRect: () => ({ top: (i-viewportStart)*100, bottom: (i-viewportStart)*100+80 }),
        closest: () => null, getAttribute: () => null
    }));
    const context = { URL, document: { location: { href: "https://m.youtube.com/" },
        documentElement: { clientHeight: 700 }, querySelectorAll: () => links } };
    vm.runInNewContext(source("YatteeShareExtension/YouTubePage.js"), context);
    const read = () => {
        let snapshot;
        context.ExtensionPreprocessingJS.run({ completionFunction: page => { snapshot = page.rows; } });
        return Array.from(snapshot, row => row.title);
    };
    const titles = (start, count) => Array.from({length: count}, (_, i) => "Video " + (start+i));
    assert.deepEqual(read(), titles(0, 300));
    viewportStart = 300;
    assert.deepEqual(read(), titles(300, 300));
    viewportStart = 640;
    assert.deepEqual(read(), [...titles(640, 10), ...titles(350, 290)]);
});

test("mobile thumbnail with duration text takes the title from its own card", () => {
    const card = { querySelector: () => ({textContent: "Cold brew at home"}) };
    const link = { href: "/watch?v=a_B-c9d8e7F", innerText: "12:01",
        getAttribute: () => null, getClientRects: () => [{}], closest: selector => selector.startsWith("[hidden]") ? null : card };
    const location = new URL("https://m.youtube.com/");
    const doc = { location, querySelectorAll: () => [link] };
    const ctx = { URL, document: doc, location, window: { ytcfg: { get: () => true } } };
    vm.runInNewContext(source("YatteeShareExtension/YouTubePage.js"), ctx);
    let shared;
    ctx.ExtensionPreprocessingJS.run({ completionFunction: result => { shared = result; } });
    assert.equal(shared.rows[0].title, "Cold brew at home");
    assert.equal(JSON.parse(vm.runInNewContext(source("Yattee/Views/Home/SignedInRecommendations.js"), ctx))[0].title, shared.rows[0].title);
});

test("Safari fallback preserves the chosen order and only offers a playlist or home link", () => {
    const links = [];
    const doc = { location: { href: "https://www.youtube.com/" }, getElementById: () => null,
        createElement: () => ({ style: {} }), body: { append: element => links.push(element) } };
    const ctx = { URL, document: doc };
    vm.runInNewContext(source("YatteeShareExtension/YouTubePage.js"), ctx);
    const target = new URL("yattee-dual://recommendation-playlist");
    target.searchParams.set("rows", JSON.stringify([{id:"b_B-c9d8e7F",title:"B"},{id:"a_B-c9d8e7F",title:"A"}]));
    ctx.ExtensionPreprocessingJS.finalize({url: "https://example.com/", label: "unrelated"});
    ctx.ExtensionPreprocessingJS.finalize({url: target.href, label: "Continue"});
    assert.equal(links.length, 1);
    assert.equal(links[0].href, target.href);
});

test("signed-in Home reads unmounted videos from the selected grid, in feed order", () => {
    const location = new URL("https://m.youtube.com/");
    const video = i => ({ videoRenderer: { videoId: String(i).padStart(11, "0"), title: {runs:[{text:"Video " + i}]} } });
    const cards = Array.from({length: 26}, (_, i) => ({richItemRenderer: {content: video(i)}}));
    cards.push({richItemRenderer: {content: {lockupViewModel: {contentId: "lockup00001", contentType: "LOCKUP_CONTENT_TYPE_VIDEO",
        metadata: {lockupMetadataViewModel: {title: {content: "New card"}}}}}}});
    cards.push({richItemRenderer: {content: {adSlotRenderer: video(50)}}});
    const tab = (selected, contents) => ({tabRenderer: {selected, content: {richGridRenderer: {contents}}}});
    const window = {ytcfg: {get: () => true}, ytInitialData: {contents: {twoColumnBrowseResultsRenderer: {
        tabs: [tab(false, [{richItemRenderer: {content: video(99)}}]), tab(true, cards)]}}}};
    const rows = JSON.parse(vm.runInNewContext(source("Yattee/Views/Home/SignedInRecommendations.js"), {
        location, URL, window, document: {querySelectorAll: () => []}
    }));
    assert.deepEqual(rows.map(r => r.title), [...Array.from({length: 26}, (_, i) => "Video " + i), "New card"]);
});

test("Home collects pages of 150 across recycled grids and retains the last partial page", () => {
    const id = i => String(i).padStart(11, "0");
    const link = i => ({
        href: "/watch?v=" + id(i), innerText: "Video " + i,
        getClientRects: () => [1], closest: () => null, getAttribute: () => null
    });
    let next = 0;
    let now = 0;
    let links = [];
    let notifyMutation = () => {};
    function mount() {
        // Each virtual grid overlaps the previous grid by one card.
        const start = Math.max(0, next-1);
        next = Math.min(326, next+17);
        links = Array.from({length: next-start}, (_, i) => link(start+i));
        notifyMutation();
    }
    mount();
    const context = {URL, location: new URL("https://www.youtube.com/"), Date: {now: () => now},
        window: {ytcfg: {get: () => true}, innerHeight: 800, scrollBy() { mount(); mount(); }},
        document: {querySelectorAll: selector => selector === "a[href]" ? links : []},
        MutationObserver: class { constructor(callback) { notifyMutation = callback; } observe() {} },
        scrollForward: true, excludedIDs: Array.from({length: 10}, (_, i) => id(i))};
    const reader = source("Yattee/Views/Home/SignedInRecommendations.js");
    for (const [start, end] of [[10, 160], [160, 310], [310, 326], [326, 326]]) {
        const output = [];
        for (let poll = 0; poll < 100 && output.length < 150; poll++) {
            now += 400;
            context.pageSize = 150-output.length;
            const reachedEnd = next === 326;
            const rows = JSON.parse(vm.runInNewContext(reader, context).rows);
            output.push(...rows.map(row => row.id));
            context.excludedIDs.push(...rows.map(row => row.id));
            if (reachedEnd && rows.length === 0) break;
        }
        assert.deepEqual(output, Array.from({length: end-start}, (_, i) => id(start+i)));
    }
});

test("mobile Home continues inside its own scrolling grid when the window cannot scroll", () => {
    const links = [];
    const grid = {scrollHeight: 4000, clientHeight: 680, scrollBy() { links.push(link("00000000002")); }};
    function link(id) {
        return {href: "/watch?v=" + id, innerText: "Video " + id, parentElement: grid,
                getClientRects: () => [1], closest: () => null, getAttribute: () => null};
    }
    links.push(link("00000000001"));
    const ctx = {
        URL, location: new URL("https://m.youtube.com/"), pageSize: 150, scrollForward: true,
        excludedIDs: ["00000000001"], window: {ytcfg: {get: () => true}, innerHeight: 800, scrollBy() {}},
        getComputedStyle: () => ({overflowY: "auto"}),
        document: {querySelectorAll: s => s === "a[href]" ? links : []}
    };
    const read = () => vm.runInNewContext(source("Yattee/Views/Home/SignedInRecommendations.js"), ctx);
    read();
    assert.deepEqual(JSON.parse(read().rows).map(v => v.id), ["00000000002"]);
});

test("pagination advances past a stale sentinel and keeps waiting for a slow continuation", () => {
    const scrolled = [];
    const marker = (name, bottom) => ({
        getClientRects: () => [{}], getBoundingClientRect: () => ({bottom}),
        scrollIntoView: () => scrolled.push(name)
    });
    const markers = [marker("old", -100), marker("next", 3000)];
    const link = (id) => ({
        href: "/watch?v=" + id, innerText: "Video " + id, getClientRects: () => [{}],
        closest: () => null, getAttribute: () => null
    });
    const links = [link("00000000001")];
    const ctx = {
        URL, location: new URL("https://m.youtube.com/"), pageSize: 1, scrollForward: true,
        excludedIDs: ["00000000001"], window: {ytcfg: {get: () => true}, innerHeight: 800},
        document: {querySelectorAll: s => s === "a[href]" ? links : markers}
    };
    const read = () => vm.runInNewContext(source("Yattee/Views/Home/SignedInRecommendations.js"), ctx);
    const first = read();
    assert.deepEqual(scrolled, ["next"]);
    assert.equal(first.pending, true);
    assert.equal(first.duplicates, true);
    links.push(link("00000000002"));
    assert.equal(JSON.parse(read().rows)[0].id, "00000000002");
    assert.deepEqual(scrolled, ["next"]);
});

test("Home and Safari preserve the upload age and views of the same mounted card", () => {
    const location = new URL("https://m.youtube.com/");
    const card = {
        querySelector: () => ({textContent:"Coffee"}),
        querySelectorAll: () => ["Uploader", "12 天前", "1.2万次观看", "4 人正在观看"].map(textContent => ({textContent}))
    };
    const link = {href:"/watch?v=a_B-c9d8e7F", innerText:"Coffee", getAttribute: () => null,
        getClientRects: () => [1], closest: sel => sel.startsWith("[hidden]") ? null : card};
    const ctx = {URL, location, document:{location, querySelectorAll:() => [link]}, window:{ytcfg:{get:() => true}}};
    vm.runInNewContext(source("YatteeShareExtension/YouTubePage.js"), ctx);
    let shared;
    ctx.ExtensionPreprocessingJS.run({completionFunction: page => { shared = page.rows; }});
    const native = JSON.parse(vm.runInNewContext(source("Yattee/Views/Home/SignedInRecommendations.js"), ctx));
    const expected = {id:"a_B-c9d8e7F", title:"Coffee", publishedText:"12 天前", viewLabel:"1.2万次观看"};
    assert.deepEqual(JSON.parse(JSON.stringify(shared)), [expected]);
    assert.deepEqual(native, [expected]);
});

test("structured recommendation renderers distinguish view counts from concurrent viewers", () => {
    const location = new URL("https://www.youtube.com/");
    const contents = [
        {videoRenderer:{videoId:"a_B-c9d8e7F", title:{simpleText:"Film"}, publishedTimeText:{simpleText:"12 days ago"}, shortViewCountText:{simpleText:"12K views"}}},
        {videoRenderer:{videoId:"b_B-c9d8e7F", title:{simpleText:"Live"}, viewCountText:{simpleText:"100 watching"}}},
        {lockupViewModel:{contentId:"c_B-c9d8e7F", contentType:"LOCKUP_CONTENT_TYPE_VIDEO", metadata:{lockupMetadataViewModel:{title:{content:"Album"},metadata:{contentMetadataViewModel:{metadataRows:[{metadataParts:[{text:{content:"3K views"}},{text:{content:"2 months ago"}}]}]}}}}}}
    ];
    const tabs = [{tabRenderer:{selected:true,content:{richGridRenderer:{contents}}}}];
    const ctx = {URL, location, window:{ytcfg:{get:() => true},ytInitialData:{contents:{singleColumnBrowseResultsRenderer:{tabs}}}}, document:{querySelectorAll:() => []}};
    const rows = JSON.parse(vm.runInNewContext(source("Yattee/Views/Home/SignedInRecommendations.js"), ctx));
    assert.deepEqual(rows.map(r => [r.publishedText, r.viewLabel]), [["12 days ago","12K views"],[undefined,undefined],["2 months ago","3K views"]]);
});
