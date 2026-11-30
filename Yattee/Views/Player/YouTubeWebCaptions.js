// Follow the caption track actually used by the standard public YouTube player.
// Leave YouTube's controls, playback, consent and sign-in UI intact.
(() => {
    if (window.top !== window || !["www.youtube.com", "m.youtube.com", "youtube.com"].includes(location.hostname)) return;
    const background = "__YATTEE_BACKGROUND__";
    let activeVideo = "", loaded = "", rows = null, panel, originalParent, previousTime = -1;
    const perLine = background !== "outline" && background !== "sharedPanel";
    let previousWidth = -1, previousHeight = -1;
    const nativeFetch = window.fetch.bind(window);
    const videoID = () => new URL(location.href).searchParams.get("v") || location.pathname.match(/^\/(?:shorts|live)\/([\w-]{11})/)?.[1];
    let pendingSince = null, initializedCC = false;
    function showNative() {
        originalParent?.classList.remove("yattee-bilingual-active");
        originalParent = null;
        pendingSince = null;
    }
    function hideNative(player) {
        if (!document.head) return;
        if (!document.getElementById("yattee-bilingual-style")) {
            const css = document.createElement("style");
            css.id = "yattee-bilingual-style";
            css.textContent = ".yattee-bilingual-active:not(.ad-showing) .ytp-caption-window-container{visibility:hidden!important}";
            document.head.append(css);
        }
        if (originalParent !== player) originalParent?.classList.remove("yattee-bilingual-active");
        originalParent = player;
        player.classList.add("yattee-bilingual-active");
        if (pendingSince === null) pendingSince = Date.now();
    }
    function reset() {
        english=null; chinese=null; askedForChinese=false; blocked=false; originalTrack=null; requestedOriginal=false; rows = null; loaded = ""; previousTime = -1;
        panel?.remove(); panel = null;
        initializedCC = false; showNative();
    }
    let english = null, chinese = null, askedForChinese = false, blocked = false, originalTrack = null;
    let requestedOriginal = false;
    const isEnglish = track => /^en(?:-|$)/i.test(track?.languageCode || "");
    const isChinese = language => /^zh-(Hans|CN)$/i.test(language || "");
    function selectOriginal(player, track) {
        if (!track || !player?.setOption || requestedOriginal) return;
        requestedOriginal = true;
        const original = { ...track };
        delete original.translationLanguage;
        player.setOption("captions", "track", original);
    }
    function parseResponse(response) {
        if (typeof response !== "string" || response.length > 6000000) return [];
        if (response.trimStart().startsWith("{")) {
            const json = JSON.parse(response);
            return (json.events || []).filter(e => Number.isFinite(e.tStartMs) && Array.isArray(e.segs)).map(e => ({
                start: e.tStartMs, end: e.tStartMs + (e.dDurationMs || 0), text: e.segs.map(s => s.utf8 || "").join("")
            })).filter(c => c.text.trim() && c.end > c.start);
        }
        const xml = new DOMParser().parseFromString(response, "text/xml");
        return Array.from(xml.querySelectorAll("body p, transcript text")).map(p => {
            const start = p.hasAttribute("t") ? Number(p.getAttribute("t")) : Number(p.getAttribute("start"))*1000;
            const duration = p.hasAttribute("d") ? Number(p.getAttribute("d")) : Number(p.getAttribute("dur"))*1000;
            return {start, end:start+duration, text:p.textContent};
        }).filter(c => c.text.trim() && c.end > c.start);
    }
    function trackRequest(value) {
        let u;
        try { u = new URL(value, location.href); } catch { return null; }
        if (u.protocol !== "https:" || !["www.youtube.com","m.youtube.com","youtube.com"].includes(u.hostname) ||
            u.pathname !== "/api/timedtext" || u.searchParams.get("v") !== videoID() ||
            !/^en(?:-|$)/i.test(u.searchParams.get("lang") || "")) return null;
        return u;
    }
    function accept(url, status, body) {
        if (url.searchParams.get("v") !== videoID()) return;
        if (activeVideo !== videoID()) { reset(); activeVideo=videoID(); }
        if (blocked) return;
        const target = url.searchParams.get("tlang");
        let parsed = [];
        if (status >= 200 && status < 300 && body) {
            try { parsed = parseResponse(body); } catch {}
        }
        if (!parsed.length || (isChinese(target) && !parsed.some(c => /\p{Script=Han}/u.test(c.text)))) {
            if (status === 429 || isChinese(target)) restoreNative(status);
            return;
        }
        if (!target) { english=parsed; requestedOriginal=false; }
        else if (isChinese(target)) chinese=parsed;
        if (english && chinese) {
            rows=[english,chinese]; loaded=activeVideo; update();
        }
    }
    function restoreNative(status) {
        blocked = true;
        showNative();
        const player = document.getElementById("movie_player");
        const selected = player?.getOption?.("captions", "track");
        if (selected?.translationLanguage && player?.isSubtitlesOn?.() !== false) {
            selectOriginal(player, originalTrack ?? (isEnglish(selected) ? selected : null));
        }
        window.webkit?.messageHandlers?.captionStatus?.postMessage(status === 429 ? "limited" : "unavailable");
    }
    function current(track, time) {
        let lo = 0, hi = track.length;
        while (lo < hi) { const mid = (lo + hi) >>> 1; if (track[mid].start <= time) lo = mid + 1; else hi = mid; }
        return lo > 0 && time < track[lo-1].end ? track[lo-1].text : "";
    }
    function setup() {
        const id = videoID();
        if (activeVideo !== id) { reset(); activeVideo = id; }
        if (!id) return;
        const player = document.getElementById("movie_player");
        if (!player || !document.querySelector("video")) return;
        // Use the ordinary CC control only when an English caption track is available.
        if (!loaded && !blocked && !player.classList.contains("ad-showing")) {
            const tracks=player.getOption?.("captions","tracklist") || [];
            const audio=player.getAudioTrack?.()?.captionTracks || [];
            const en=[...tracks,...audio].find(t=>isEnglish(t) && t.kind!=="asr") ||
                     [...tracks,...audio].find(isEnglish);
            const selected=player.getOption?.("captions","track");
            const zh = (player.getOption?.("captions", "translationLanguages") || []).find(t => isChinese(t.languageCode));
            if (pendingSince !== null && Date.now() - pendingSince >= 8000) { restoreNative(); return; }
            if (!((en || isEnglish(selected)) && (zh || isChinese(selected?.translationLanguage?.languageCode)))) return;
            if (initializedCC && player.isSubtitlesOn?.() === false) { showNative(); return; }
            hideNative(player);
            if (!initializedCC) {
                initializedCC = true;
                if (player.isSubtitlesOn?.() === false) player.toggleSubtitlesOn?.();
            }
            if (!english) {
                if (!isEnglish(selected)) selectOriginal(player, en);
                else if (selected.translationLanguage &&
                         (chinese || !isChinese(selected.translationLanguage.languageCode))) {
                    // YouTube can restore a translated track before our first tick.
                    // Keep its returned cues and request the missing source track.
                    selectOriginal(player, selected);
                }
            }
            if (english && !chinese && !askedForChinese && (isEnglish(selected) || en)) {
                if (zh) {
                    askedForChinese=true;
                    originalTrack={...(isEnglish(selected) ? selected : en)};
                    delete originalTrack.translationLanguage;
                    player.setOption("captions","track",{...(isEnglish(selected) ? selected : en),translationLanguage:zh});
                }
            }
        }
        update();
    }
    function fitBackdrop() {
        const bounds = panel.getBoundingClientRect();
        const bands = [];
        for (const line of [panel.children[0], panel.children[1]]) {
            const box = line.getBoundingClientRect();
            const visualLines = [];
            for (const rect of line.children[0].getClientRects()) {
                if (!rect.width) continue;
                const last = visualLines[visualLines.length - 1];
                if (last && Math.abs(last.top - rect.top) < 0.5) {
                    // Different bidi runs can produce more than one fragment on a visual line.
                    last.left = Math.min(rect.left, last.left);
                    last.right = Math.max(rect.right, last.right);
                } else visualLines.push({top: rect.top, left: rect.left, right: rect.right});
            }
            const pitch = box.height / visualLines.length;
            visualLines.forEach((row, index) => bands.push({
                width: row.right - row.left, top: box.top - bounds.top + index * pitch,
                bottom: box.top - bounds.top + (index + 1) * pitch, left: row.left - bounds.left
            }));
        }
        if (!bands.length) return;
        const first = bands[0], last = bands[bands.length - 1];
        const points = [];
        const point = (px, py) => points.push(px + "px " + py + "px");
        point(first.left, first.top);
        point(first.left + first.width, first.top);
        for (let i = 1; i < bands.length; i++) {
            point(bands[i - 1].left + bands[i - 1].width, bands[i].top);
            point(bands[i].left + bands[i].width, bands[i].top);
        }
        point(last.left + last.width, last.bottom);
        point(last.left, last.bottom);
        for (let i = bands.length - 1; i > 0; i--) {
            point(bands[i].left, bands[i].top);
            point(bands[i - 1].left, bands[i].top);
        }
        panel.children[2].style.clipPath = "polygon(" + points.join(",") + ")";
    }
    function update() {
        if (!rows) return;
        const video = document.querySelector("#movie_player video") || document.querySelector("video");
        const parent = video?.closest("#movie_player") || video?.parentElement;
        if (!parent || !video) return;
        if (parent.isSubtitlesOn?.() === false) {
            if (panel) panel.hidden = true;
            previousTime = -1;
            return;
        }
        if (!panel || !panel.isConnected || originalParent !== parent) {
            panel?.remove();
            hideNative(parent);
            panel = document.createElement("div");
            panel.style.cssText = "position:absolute;bottom:2%;left:50%;transform:translateX(-50%);max-width:92%;width:max-content;box-sizing:border-box;padding:.45em .9em;pointer-events:none;z-index:50;text-align:center;line-height:1.42;font-family:Arial,'PingFang SC',sans-serif;font-weight:400;white-space:normal";
            if (background === "sharedPanel") {
                panel.style.background = "rgba(16,16,16,.76)";
                panel.style.borderRadius = ".65em";
            }
            for (const color of ["#ffff00", "#ffffff"]) {
                const line = document.createElement("div");
                const text = document.createElement("span");
                text.style.color = color;
                if (background === "outline") {
                    text.style.webkitTextStroke = ".10em #101010";
                    text.style.paintOrder = "stroke fill";
                } else if (perLine) {
                    text.style.cssText = "padding:0 .25em;-webkit-box-decoration-break:clone;box-decoration-break:clone";
                    text.style.color = color;
                }
                line.append(text);
                panel.append(line);
            }
            if (perLine) {
                panel.style.textAlign = "center";
                const backdrop = document.createElement("div");
                backdrop.style.cssText = "position:absolute;inset:0;z-index:-1;background:rgba(8,8,8,.75)";
                panel.append(backdrop);
            }
            parent.append(panel); previousTime=-1;
        }
        const time = Math.round(video.currentTime*1000);
        if (parent.classList.contains("ad-showing")) { panel.hidden = true; previousTime=-1; return; }
        const height = Math.min(video.clientHeight || parent.clientWidth * 9 / 16,
            video.videoWidth && video.videoHeight ? parent.clientWidth * video.videoHeight / video.videoWidth : parent.clientWidth * 9 / 16);
        panel.style.fontSize = Math.max(15, height * .042) + "px";
        const resized = previousWidth !== parent.clientWidth || previousHeight !== height;
        if (time === previousTime && !resized) return;
        const wasHidden = panel.hidden;
        previousTime = time; previousWidth = parent.clientWidth; previousHeight = height;
        const top = current(rows[0], time), bottom = current(rows[1], time);
        const en = panel.children[0].children[0], zh = panel.children[1].children[0];
        const changed = en.textContent !== top || zh.textContent !== bottom;
        if (changed) { en.textContent = top; zh.textContent = bottom; }
        panel.hidden = !(top && bottom);
        if (perLine && !panel.hidden && (changed || resized || wasHidden)) fitBackdrop();
    }
    // Read only the caption responses the official player itself requested. Its
    // own English and Auto-translate controls issue both requests in this session.
    function startRequest(url) {
        if (!url) return;
        const player = document.getElementById("movie_player");
        const zh = player?.getOption?.("captions", "translationLanguages")?.some(t => isChinese(t.languageCode));
        if (activeVideo !== videoID()) { reset(); activeVideo = videoID(); }
        if (!blocked && (zh || isChinese(url.searchParams.get("tlang"))) && player && player.isSubtitlesOn?.() !== false) {
            initializedCC = true;
            hideNative(player);
        }
    }
    const xhrOpen=XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open=function(method, value, ...rest) {
        const result=xhrOpen.call(this,method,value,...rest);
        const url=trackRequest(value);
        startRequest(url);
        if (url) this.addEventListener("load",()=>{
            try {
                if (this.responseType==="json") accept(url,this.status,JSON.stringify(this.response));
                else if (!this.responseType || this.responseType==="text") accept(url,this.status,this.responseText);
                else if (this.responseType==="arraybuffer" && this.response) accept(url,this.status,new TextDecoder().decode(this.response));
            } catch {}
        },{once:true});
        return result;
    };
    window.fetch=function(resource,init) {
        const response=nativeFetch(resource,init);
        const url=trackRequest(resource instanceof Request ? resource.url : resource);
        startRequest(url);
        if (url) response.then(async r=>accept(url,r.status,await r.clone().text())).catch(()=>{});
        return response;
    };
    document.addEventListener("timeupdate",update,true);
    window.addEventListener("pagehide",reset);
    document.addEventListener("loadedmetadata",setup,true);
    setInterval(setup,250);
})();
