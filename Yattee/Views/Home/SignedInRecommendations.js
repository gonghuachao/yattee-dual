(() => {
    if (location.protocol !== "https:" || !["youtube.com", "www.youtube.com", "m.youtube.com"].includes(location.hostname) || location.pathname !== "/") return;
    const loggedIn = window.ytcfg?.get?.("LOGGED_IN");
    if (loggedIn !== true) return loggedIn === false ? "signed-out" : undefined;
    // The reader supplies the current selection's IDs on each poll. Filtering
    // before the limit lets later cards through even when the first grid stays mounted.
    const seen = new Set(typeof excludedIDs === "undefined" ? [] : excludedIDs);
    const limit = typeof pageSize === "undefined" ? 28 : pageSize;
    const rows = new Map();
    function add(id, value) {
        const title = (value || "").trim().replace(/\s+/g, " ");
        if (rows.size < limit && /^[\w-]{11}$/.test(id || "") && !seen.has(id) && !rows.has(id) && title && !/^[\d: ]+$/.test(title)) {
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
    return JSON.stringify([...rows.values()]);
})()
