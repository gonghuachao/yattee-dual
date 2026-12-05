// Safari runs this on an explicit share. Only export visible, public video links.
var ExtensionPreprocessingJS = {
    run: function (request) {
        function readMetadata(parts) {
            const values = parts.flatMap(part => (part || "").split(/\s*[·•]\s*/)).map(part => part.trim()).filter(part => part.length <= 64);
            const viewLabel = values.find(part => /^(?:no views|[\d.,\s万萬亿億千百KMB]+\s*(?:views?\b|次(?:观看|觀看|播放|瀏覽))|(?:观看次数|觀看次數|播放量)[：:])/i.test(part));
            const publishedText = values.find(part => /^(?:(?:streamed|premiered)\s+)?(?:\d+|an?|one)\s+(?:second|minute|hour|day|week|month|year)s?\s+ago$|^(?:yesterday|today|昨天|今天)$|^\d+\s*(?:秒钟?|分鐘|分钟|個?小時|个?小时|天|週|周|个?月|個月|年)前$/i.test(part));
            return Object.fromEntries(Object.entries({viewLabel, publishedText}).filter(([, value]) => value));
        }
        function mountedMetadata(card) {
            const nodes = card?.querySelectorAll?.("#metadata-line > span, .inline-metadata-item, .yt-content-metadata-view-model__metadata-text, .yt-content-metadata-view-model__metadata-row > span") || [];
            return readMetadata(Array.from(nodes, node => node.textContent));
        }
        const page = new URL(document.location.href);
        const result = { url: page.href };
        const official = ["youtube.com", "www.youtube.com", "m.youtube.com"].includes(page.hostname);
        if (!official) { request.completionFunction({}); return; }
        if (page.pathname === "/") {
            const visible = [];
            // Keep two native pages, favoring the user's current scroll position.
            const maxRows = 300;
            const after = [];
            const before = [];
            const seen = new Set();
            for (const link of document.querySelectorAll("a[href]")) {
                if (!link.getClientRects().length || link.closest("[hidden], [aria-hidden='true'], ytd-ad-slot-renderer, ytd-promoted-video-renderer, ytm-promoted-video-renderer")) continue;
                const url = new URL(link.href, page);
                if (!["www.youtube.com", "youtube.com", "m.youtube.com"].includes(url.hostname)) continue;
                const id = url.pathname === "/watch" ? url.searchParams.get("v") : /^\/(?:shorts|live)\/([\w-]{11})\/?$/.exec(url.pathname)?.[1];
                if (!id || !/^[\w-]{11}$/.test(id) || seen.has(id)) continue;
                const card = link.closest("yt-lockup-view-model, ytm-lockup-view-model, ytd-rich-item-renderer, ytm-rich-item-renderer, ytm-video-with-context-renderer, ytm-media-item");
                const heading = card?.querySelector?.("h3, [role=heading], #video-title, .yt-lockup-metadata-view-model__title");
                const candidates = [heading?.textContent, link.getAttribute("title"), link.innerText, link.getAttribute("aria-label"), link.querySelector?.("img")?.alt];
                const title = candidates.map(value => (value || "").trim().replace(/\s+/g, " ")).find(value => value && !/^[\d: ]+$/.test(value));
                if (!title || /^[\d: ]+$/.test(title)) continue;
                seen.add(id);
                const rect = link.getBoundingClientRect?.();
                const inView = rect && rect.bottom > 0 && rect.top < document.documentElement.clientHeight;
                const group = inView ? visible : rect?.bottom <= 0 ? before : after;
                if (group === before && group.length === maxRows) group.shift();
                if (group.length < maxRows) group.push({ id, title: Array.from(title).slice(0, 140).join(""), ...mountedMetadata(card) });
            }
            const forward = visible.concat(after).slice(0, maxRows);
            const remaining = maxRows - forward.length;
            result.rows = remaining > 0 ? forward.concat(before.slice(-remaining)) : forward;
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
    },
    finalize: function (args) {
        const page = new URL(document.location.href);
        if (page.protocol !== "https:" || !["youtube.com", "www.youtube.com", "m.youtube.com"].includes(page.hostname) || page.pathname !== "/") return;
        let target;
        try { target = new URL(args.url); } catch { return; }
        if (target.protocol !== "yattee-dual:" || !["recommendation-playlist", "recommended-home"].includes(target.host)) return;
        document.getElementById("yattee-open-selection")?.remove();
        const link = document.createElement("a");
        link.id = "yattee-open-selection";
        link.href = target.href;
        link.textContent = args.label;
        link.style.cssText = "position:fixed;bottom:8%;left:50%;transform:translateX(-50%);z-index:2147483647;padding:14px 22px;border-radius:14px;background:#176cd1;color:white;font:600 18px system-ui;text-decoration:none";
        document.body.append(link);
    }
};
