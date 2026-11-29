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
        const title = (a.getAttribute("title") || a.innerText || a.getAttribute("aria-label") || "").trim().replace(/\s+/g, " ");
        if (!/^[\w-]{11}$/.test(id || "") || rows.has(id) || !title || /^[\d: ]+$/.test(title)) continue;
        rows.set(id, {id, title: Array.from(title).slice(0, 140).join("")});
        if (rows.size === 28) break;
    }
    if (rows.size) return JSON.stringify([...rows.values()]);
})()
