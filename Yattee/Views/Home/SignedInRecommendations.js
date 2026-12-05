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
    const requested = typeof pageSize === "undefined" ? 150 : pageSize;
    const observe = typeof excludedIDs !== "undefined" && typeof MutationObserver !== "undefined";
    const state = window[key] ?? {rows: new Map()};
    const rows = state.rows;
    state.seen = new Set(typeof excludedIDs === "undefined" ? [] : excludedIDs);
    for (const id of rows.keys()) if (state.seen.has(id)) rows.delete(id);
    // Keep unconsumed cards from a mounted continuation, including its tail
    // when a native page ends partway through the grid.
    const limit = observe ? 1600 : requested;
    let duplicates = false;
    function readMetadata(parts) {
        const values = parts.flatMap(part => (part || "").split(/\s*[·•]\s*/)).map(part => part.trim()).filter(part => part.length <= 64);
        const viewLabel = values.find(part => /^(?:no views|[\d.,\s万萬亿億千百KMB]+\s*(?:views?\b|次(?:观看|觀看|播放|瀏覽))|(?:观看次数|觀看次數|播放量)[：:])/i.test(part));
        const publishedText = values.find(part => /^(?:(?:streamed|premiered)\s+)?(?:\d+|an?|one)\s+(?:second|minute|hour|day|week|month|year)s?\s+ago$|^(?:yesterday|today|昨天|今天)$|^\d+\s*(?:秒钟?|分鐘|分钟|個?小時|个?小时|天|週|周|个?月|個月|年)前$/i.test(part));
        return {viewLabel, publishedText};
    }
    function mountedMetadata(card) {
        const nodes = card?.querySelectorAll?.("#metadata-line > span, .inline-metadata-item, .yt-content-metadata-view-model__metadata-text, .yt-content-metadata-view-model__metadata-row > span") || [];
        return readMetadata(Array.from(nodes, node => node.textContent));
    }
    function add(id, value, metadata) {
        if (state.seen.has(id)) { duplicates = true; return; }
        const title = (value || "").trim().replace(/\s+/g, " ");
        const existing = rows.get(id);
        if (existing) {
            if (metadata?.publishedText) existing.publishedText ??= metadata.publishedText;
            if (metadata?.viewLabel) existing.viewLabel ??= metadata.viewLabel;
            return;
        }
        if (rows.size < limit && /^[\w-]{11}$/.test(id || "") && title && !/^[\d: ]+$/.test(title)) {
            rows.set(id, {id, title: Array.from(title).slice(0, 140).join(""), ...metadata});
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
            if (video) {
                const text = field => field?.simpleText ?? field?.runs?.map(run => run.text).join("");
                const publishedText = text(video.publishedTimeText)?.trim().slice(0, 64);
                const count = text(video.shortViewCountText) ?? text(video.viewCountText);
                const live = video.badges?.some(b => b.metadataBadgeRenderer?.style === "BADGE_STYLE_TYPE_LIVE_NOW");
                add(video.videoId, text(video.title), {publishedText, viewLabel: live || /watching|正在观看|正在觀看/i.test(count || "") ? undefined : count?.trim().slice(0, 64)});
            }
            const lockup = content.lockupViewModel;
            if (lockup?.contentType === "LOCKUP_CONTENT_TYPE_VIDEO") {
                const metadata = lockup.metadata?.lockupMetadataViewModel;
                const parts = metadata?.metadata?.contentMetadataViewModel?.metadataRows?.flatMap(row =>
                    (row.metadataParts || []).filter(part => !part.text?.commandRuns?.length).map(part => part.text?.content)) || [];
                add(lockup.contentId, metadata?.title?.content, readMetadata(parts));
            }
            if (item.itemSectionRenderer) collect(item.itemSectionRenderer.contents);
        }
    }
    collect(home?.richGridRenderer?.contents ?? home?.sectionListRenderer?.contents);
    let lastCardLink;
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
            if (id && title) lastCardLink = a;
            add(id, title, mountedMetadata(card));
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
    const batch = JSON.stringify(Array.from(rows.values()).slice(0, requested));
    if (typeof scrollForward === "undefined") return batch;
    let pending = false;
    if (scrollForward && rows.size === 0) {
        const markers = document.querySelectorAll("ytd-continuation-item-renderer, ytm-continuation-item-renderer");
        // Old continuations can remain mounted above the current viewport.
        const next = Array.from(markers).reverse().find(el =>
            el.getClientRects().length && el.getBoundingClientRect().bottom >= 0 &&
            !el.closest?.("[hidden], [aria-hidden='true'], #secondary, ytd-comments"));
        pending = Boolean(next);
        // Detached WebKit views can throttle a grid's follow-up layout to one second.
        // Drain mounted cards and allow that layout before advancing another screen.
        const now = Date.now();
        if (state.lastScrollAt == null || now - state.lastScrollAt >= 1200) {
            state.lastScrollAt = now;
            if (next) next.scrollIntoView({block: "end"});
            else {
                let scroller = lastCardLink?.parentElement;
                while (scroller && scroller !== document.scrollingElement) {
                    if (scroller.scrollHeight > scroller.clientHeight &&
                        /^(auto|scroll)$/.test(getComputedStyle(scroller).overflowY)) break;
                    scroller = scroller.parentElement;
                }
                if (scroller && scroller !== document.scrollingElement) scroller.scrollBy(0, scroller.clientHeight);
                else window.scrollBy(0, Math.max(600, window.innerHeight));
            }
        }
    }
    return {rows: batch, pending, duplicates};
})()
