// Follow the caption track actually used by the standard public YouTube player.
// Leave YouTube's controls, playback, consent and sign-in UI intact.
(() => {
    if (window.top !== window || !["www.youtube.com", "m.youtube.com", "youtube.com"].includes(location.hostname)) return;
    let activeVideo = "", sequence = 0, loaded = "", rows = null, panel, originalParent, previousTime = -1;
    const handled = new Set();
    const videoID = () => new URL(location.href).searchParams.get("v") || location.pathname.match(/^\/(?:shorts|live)\/([\w-]{11})/)?.[1];
    function reset() {
        sequence++; handled.clear(); rows = null; loaded = ""; previousTime = -1;
        panel?.remove(); panel = null;
        originalParent?.classList.remove("yattee-bilingual-active"); originalParent = null;
    }
    const validTrack = url => {
        if (url.protocol !== "https:" || !["www.youtube.com","m.youtube.com","youtube.com"].includes(url.hostname) ||
            url.pathname !== "/api/timedtext" || url.searchParams.get("v") !== activeVideo) return false;
        return !url.searchParams.has("tlang") && /^en(?:-|$)/i.test(url.searchParams.get("lang") || "");
    };
    function cues(json) {
        return (json.events || []).filter(e => Number.isFinite(e.tStartMs) && Array.isArray(e.segs)).map(e => ({
            start: e.tStartMs, end: e.tStartMs + (e.dDurationMs || 0),
            text: e.segs.map(s => s.utf8 || "").join("").replace(/\s+/g, " ").trim()
        })).filter(c => c.text && c.end > c.start).sort((a,b) => a.start - b.start);
    }
    async function requestTracks(raw) {
        const url = new URL(raw);
        if (!validTrack(url) || handled.has(activeVideo) || loaded === activeVideo) return;
        const generation = sequence;
        handled.add(activeVideo);
        url.searchParams.set("fmt","json3");
        const translated = new URL(url); translated.searchParams.set("tlang","zh-Hans");
        async function fetchCues(u) {
            const response = await fetch(u, {credentials:"same-origin"});
            if (!response.ok) throw Error(String(response.status));
            return cues(await response.json());
        }
        try {
            const [english,chinese] = await Promise.all([fetchCues(url), fetchCues(translated)]);
            if (sequence !== generation || !english.length || !chinese.some(c => /\p{Script=Han}/u.test(c.text))) return;
            rows = [english,chinese]; loaded = activeVideo; update();
        } catch { /* Keep the ordinary player captions available on failure. */ }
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
        if (!handled.has(id) && !loaded) {
            const tracks = player.getOption?.("captions","tracklist") || [];
            const english = tracks.find(t => t.languageCode === "en" && t.kind !== "asr") || tracks.find(t => t.languageCode === "en");
            const selected = player.getOption?.("captions","track");
            if (english && selected?.languageCode !== "en") player.setOption?.("captions","track", english);
            if (player.isSubtitlesOn?.() === false && !player.classList.contains("ad-showing")) player.toggleSubtitlesOn?.();
            for (const r of performance.getEntriesByType("resource").slice(-180)) if (r.name.includes("/api/timedtext?")) requestTracks(r.name);
        }
        update();
    }
    function update() {
        if (!rows) return;
        const video = document.querySelector("#movie_player video") || document.querySelector("video");
        const parent = video?.closest("#movie_player") || video?.parentElement;
        if (!parent || !video) return;
        if (!panel || !panel.isConnected || originalParent !== parent) {
            panel?.remove(); originalParent?.classList.remove("yattee-bilingual-active");
            if (!document.getElementById("yattee-bilingual-style")) {
                const css = document.createElement("style"); css.id = "yattee-bilingual-style";
                css.textContent = ".yattee-bilingual-active .ytp-caption-window-container{visibility:hidden!important}";
                document.head.append(css);
            }
            originalParent = parent; parent.classList.add("yattee-bilingual-active");
            panel = document.createElement("div");
            panel.style.cssText = "position:absolute;bottom:2%;left:50%;transform:translateX(-50%);max-width:92%;width:max-content;box-sizing:border-box;padding:.45em .9em;background:rgba(16,16,16,.76);border-radius:.65em;pointer-events:none;z-index:50;text-align:center;line-height:1.42;font-family:Arial,'PingFang SC',sans-serif;font-weight:400;white-space:normal";
            for (const color of ["#ffff00","#ffffff"]) { const line = document.createElement("div"); line.style.color=color; panel.append(line); }
            parent.append(panel); previousTime=-1;
        }
        const time = Math.round(video.currentTime*1000);
        if (parent.classList.contains("ad-showing")) { panel.hidden = true; previousTime=-1; return; }
        if (time === previousTime) return;
        previousTime = time;
        const top=current(rows[0], time), bottom=current(rows[1], time);
        panel.children[0].textContent=top; panel.children[1].textContent=bottom;
        panel.style.fontSize = Math.max(15,Math.min(44,parent.clientWidth*.022))+"px";
        panel.hidden=!(top || bottom);
    }
    new PerformanceObserver(list => {
        const id=videoID();
        if (id !== activeVideo) { reset(); activeVideo=id; }
        for (const entry of list.getEntries()) if (entry.name.includes("/api/timedtext?")) requestTracks(entry.name);
    }).observe({type:"resource",buffered:true});
    document.addEventListener("timeupdate",update,true);
    window.addEventListener("pagehide",reset);
    setInterval(setup,900);
})();
