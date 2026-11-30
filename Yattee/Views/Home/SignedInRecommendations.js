(() => {
    const key = Symbol.for("yattee.signedInHomeRows");
    function homeStatus() {
        if (location.protocol !== "https:" || !["youtube.com", "www.youtube.com", "m.youtube.com"].includes(location.hostname) || location.pathname !== "/") return;
        return window.ytcfg?.get?.("LOGGED_IN");
    }
    const loggedIn = homeStatus();
    if (loggedIn !== true) {
        window[key]?.observer.disconnect();
        delete window[key];
        return loggedIn === false ? "signed-out" : undefined;
    }
    const requested = typeof pageSize === "undefined" ? 28 : pageSize;
    const observe = typeof excludedIDs !== "undefined" && typeof MutationObserver !== "undefined";
    const state = window[key] ?? {rows: new Map()};
    const rows = state.rows;
    state.seen = new Set(typeof excludedIDs === "undefined" ? [] : excludedIDs);
    for (const id of rows.keys()) if (state.seen.has(id)) rows.delete(id);
    // Keep unconsumed cards from a mounted continuation, including its tail
    // when a native page ends partway through the grid.
    const limit = observe ? 1600 : requested;
    function add(id, value) {
        const title = (value || "").trim().replace(/\s+/g, " ");
        if (rows.size < limit && /^[\w-]{11}$/.test(id || "") && !state.seen.has(id) && !rows.has(id) && title && !/^[\d: ]+$/.test(title)) {
            rows.set(id, {id, title: Array.from(title).slice(0, 140).join("")});
        }
    }
    // The selected Home grid includes cards that WebKit has not laid out yet.
    const contents = window.ytInitialData?.contents;
    const tabs = (contents?.twoColumnBrowseResultsRenderer ?? contents?.singleColumnBrowseResultsRenderer)?.tabs;
    const home = tabs?.find(tab => tab.tabRenderer?.selected)?.tabRenderer?.content;
    function collect(items) {
        for (const item of items || []) {
            if (rows.size === limit) break;
            const content = item.richItemRenderer?.content ?? item;
            const video = content.videoRenderer ?? content.videoWithContextRenderer ?? content.gridVideoRenderer;
            if (video) add(video.videoId, video.title?.simpleText ?? video.title?.runs?.map(run => run.text).join(""));
            const lockup = content.lockupViewModel;
            if (lockup?.contentType === "LOCKUP_CONTENT_TYPE_VIDEO") {
                add(lockup.contentId, lockup.metadata?.lockupMetadataViewModel?.title?.content);
            }
            if (item.itemSectionRenderer) collect(item.itemSectionRenderer.contents);
        }
    }
    collect(home?.richGridRenderer?.contents ?? home?.sectionListRenderer?.contents);
    function collectMountedCards() {
        for (const a of document.querySelectorAll("a[href]")) {
            if (!a.getClientRects().length || a.closest("[hidden], [aria-hidden='true'], ytd-ad-slot-renderer, ytd-promoted-video-renderer, ytm-promoted-video-renderer")) continue;
            const url = new URL(a.href, location.href);
            if (url.protocol !== "https:" || !["youtube.com", "www.youtube.com", "m.youtube.com"].includes(url.hostname)) continue;
            const id = url.pathname === "/watch" ? url.searchParams.get("v") : /^\/(?:shorts|live)\/([\w-]{11})\/?$/.exec(url.pathname)?.[1];
            const card = a.closest("yt-lockup-view-model, ytm-lockup-view-model, ytd-rich-item-renderer, ytm-rich-item-renderer, ytm-video-with-context-renderer, ytm-media-item");
            const heading = card?.querySelector?.("h3, [role=heading], #video-title, .yt-lockup-metadata-view-model__title");
            const title = [heading?.textContent, a.getAttribute("title"), a.innerText, a.getAttribute("aria-label"), a.querySelector?.("img")?.alt]
                .map(value => (value || "").trim().replace(/\s+/g, " ")).find(value => value && !/^[\d: ]+$/.test(value));
            add(id, title);
            if (rows.size === limit) break;
        }
    }
    collectMountedCards();
    if (observe && !state.observer) {
        // WebKit may emit multiple scroll/layout events between native polls.
        // Capture each mounted grid while its links are still in the document.
        state.observer = new MutationObserver(() => {
            if (homeStatus() === true) {
                collectMountedCards();
            } else {
                state.observer.disconnect();
                delete window[key];
            }
        });
        state.observer.observe(document.documentElement, {childList: true, subtree: true});
        window[key] = state;
    }
    return JSON.stringify(Array.from(rows.values()).slice(0, requested));
})()
