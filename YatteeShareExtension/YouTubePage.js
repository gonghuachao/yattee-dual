// Safari runs this on an explicit share. Only export visible, public video links.
var ExtensionPreprocessingJS = {
    run: function (request) {
        const page = new URL(document.location.href);
        const result = { url: page.href };
        const official = ["youtube.com", "www.youtube.com", "m.youtube.com"].includes(page.hostname);
        if (!official) { request.completionFunction({}); return; }
        if (page.pathname === "/") {
            const visible = [];
            const others = [];
            const seen = new Set();
            for (const link of document.querySelectorAll("a[href]")) {
                if (!link.getClientRects().length || link.closest("[hidden], [aria-hidden='true'], ytd-ad-slot-renderer, ytd-promoted-video-renderer, ytm-promoted-video-renderer")) continue;
                const url = new URL(link.href, page);
                if (!["www.youtube.com", "youtube.com", "m.youtube.com"].includes(url.hostname)) continue;
                const id = url.pathname === "/watch" ? url.searchParams.get("v") : /^\/(?:shorts|live)\/([\w-]{11})\/?$/.exec(url.pathname)?.[1];
                if (!id || !/^[\w-]{11}$/.test(id) || seen.has(id)) continue;
                const title = (link.getAttribute("title") || link.innerText || link.getAttribute("aria-label") || "").trim().replace(/\s+/g, " ");
                if (!title || /^[\d: ]+$/.test(title)) continue;
                seen.add(id);
                const rect = link.getBoundingClientRect?.();
                const inView = rect && rect.bottom > 0 && rect.top < document.documentElement.clientHeight;
                const group = inView ? visible : others;
                if (group.length < 160) group.push({ id, title: Array.from(title).slice(0, 140).join("") });
            }
            result.rows = visible.concat(others).slice(0, 160);
        } else if (official && (page.pathname === "/watch" || /^\/(?:live|shorts|clip)\//.test(page.pathname))) {
            // Safari's share item can lag behind a navigation inside YouTube's web app.
            result.url = page.href;
            if (page.pathname.startsWith("/clip/")) {
                const player = document.getElementById("movie_player");
                const id = player?.getVideoData?.()?.video_id || document.querySelector('meta[itemprop="videoId"]')?.content;
                const seconds = document.querySelector("video")?.currentTime;
                if (/^[\w-]{11}$/.test(id || "") && Number.isFinite(seconds) && seconds >= 0) {
                    result.url = "https://www.youtube.com/watch?v=" + id + "&t=" + Math.floor(seconds);
                }
            }

        }
        request.completionFunction(result);
    }
};
