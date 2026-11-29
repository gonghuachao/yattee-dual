(() => {
    if (location.protocol !== "https:" || !["youtube.com", "www.youtube.com", "m.youtube.com"].includes(location.hostname) || location.pathname !== "/") return;
    const loggedIn = window.ytcfg?.get?.("LOGGED_IN");
    if (loggedIn !== true) return loggedIn === false ? "signed-out" : undefined;
    const rows = new Map();
    for (const a of document.querySelectorAll("a[href]")) {
        if (!a.getClientRects().length || a.closest("[hidden], [aria-hidden='true'], ytd-ad-slot-renderer, ytd-promoted-video-renderer, ytm-promoted-video-renderer")) continue;
        const url = new URL(a.href, location.href);
        if (url.protocol !== "https:" || !["youtube.com", "www.youtube.com", "m.youtube.com"].includes(url.hostname)) continue;
        const id = url.pathname === "/watch" ? url.searchParams.get("v") : /^\/(?:shorts|live)\/([\w-]{11})\/?$/.exec(url.pathname)?.[1];
        const card = a.closest("yt-lockup-view-model, ytm-lockup-view-model, ytd-rich-item-renderer, ytm-rich-item-renderer, ytm-video-with-context-renderer, ytm-media-item");
        const heading = card?.querySelector?.("h3, [role=heading], #video-title, .yt-lockup-metadata-view-model__title");
        const title = [heading?.textContent, a.getAttribute("title"), a.innerText, a.getAttribute("aria-label"), a.querySelector?.("img")?.alt]
            .map(value => (value || "").trim().replace(/\s+/g, " ")).find(value => value && !/^[\d: ]+$/.test(value));
        if (!/^[\w-]{11}$/.test(id || "") || rows.has(id) || !title || /^[\d: ]+$/.test(title)) continue;
        rows.set(id, {id, title: Array.from(title).slice(0, 140).join("")});
        if (rows.size === 28) break;
    }
    if (rows.size) return JSON.stringify([...rows.values()]);
})()
