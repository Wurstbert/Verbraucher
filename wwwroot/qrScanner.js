import "/_content/ReactorBlazorQRCodeScanner/jsQR.js";

let stream = null;
let running = false;
let generation = 0;
let dotNetRef = null;
let lastCode = null;
let lastCodeAt = 0;

function getElement(id) {
    return document.getElementById(id);
}

function cleanupStream() {
    if (stream) {
        for (const track of stream.getTracks()) {
            try { track.stop(); } catch { /* egal */ }
        }
        stream = null;
    }

    const video = getElement("qr-video");
    if (video) {
        try { video.pause(); } catch { /* egal */ }
        video.srcObject = null;
    }
}

function handleVisibilityChange() {
    if (!running || document.visibilityState !== "visible") {
        return;
    }

    const video = getElement("qr-video");
    const liveTracks = stream ? stream.getVideoTracks().filter(t => t.readyState === "live") : [];

    // Nach Bildschirm-aus liefern mobile Browser den Kamerastream oft nicht
    // mehr weiter bzw. beenden die Tracks. Dann neu öffnen statt auf einem
    // eingefrorenen Frame zu scannen.
    if (!video || liveTracks.length === 0) {
        openCamera();
        return;
    }

    try {
        const playResult = video.play();
        if (playResult && typeof playResult.catch === "function") {
            playResult.catch(() => { /* wird beim nächsten Sichtbarwerden erneut versucht */ });
        }
    } catch { /* egal */ }
}

async function openCamera() {
    const myGeneration = ++generation;
    cleanupStream();

    const canvas = getElement("qr-canvas");
    const loading = getElement("qr-loading");
    const output = getElement("qr-output");

    if (canvas) {
        canvas.hidden = true;
    }
    if (output) {
        output.hidden = true;
    }
    if (loading) {
        loading.hidden = false;
        loading.textContent = "Kamera wird gestartet ...";
    }

    let newStream;
    try {
        newStream = await navigator.mediaDevices.getUserMedia({
            audio: false,
            video: {
                facingMode: { ideal: "environment" },
                width: { ideal: 1280 },
                height: { ideal: 720 }
            }
        });
    } catch (error) {
        if (running && myGeneration === generation && loading) {
            loading.textContent = "Kamera konnte nicht gestartet werden: " + (error && error.message ? error.message : error);
        }
        return;
    }

    if (!running || myGeneration !== generation) {
        newStream.getTracks().forEach(track => track.stop());
        return;
    }

    stream = newStream;

    const video = getElement("qr-video");
    if (!video) {
        cleanupStream();
        return;
    }

    video.srcObject = stream;
    video.muted = true;
    video.setAttribute("playsinline", "");
    video.setAttribute("muted", "");

    stream.getVideoTracks().forEach(track => {
        track.addEventListener("ended", () => {
            if (running && myGeneration === generation && document.visibilityState === "visible") {
                openCamera();
            }
        });
    });

    try {
        await video.play();
    } catch {
        // Kann fehlschlagen, während die Seite noch unsichtbar ist;
        // handleVisibilityChange versucht es beim Aufwachen erneut.
    }

    if (!running || myGeneration !== generation) {
        return;
    }

    requestAnimationFrame(() => tick(myGeneration));
}

function drawCorner(ctx, begin, end) {
    ctx.beginPath();
    ctx.moveTo(begin.x, begin.y);
    ctx.lineTo(end.x, end.y);
    ctx.lineWidth = 4;
    ctx.strokeStyle = "#FF3B58";
    ctx.stroke();
}

function drawLocation(ctx, location) {
    drawCorner(ctx, location.topLeftCorner, location.topRightCorner);
    drawCorner(ctx, location.topRightCorner, location.bottomRightCorner);
    drawCorner(ctx, location.bottomRightCorner, location.bottomLeftCorner);
    drawCorner(ctx, location.bottomLeftCorner, location.topLeftCorner);
}

function tick(myGeneration) {
    if (!running || myGeneration !== generation) {
        return;
    }

    const video = getElement("qr-video");
    const canvas = getElement("qr-canvas");
    const loading = getElement("qr-loading");

    if (video && canvas &&
        document.visibilityState === "visible" &&
        video.readyState >= video.HAVE_ENOUGH_DATA &&
        video.videoWidth > 0) {

        const targetWidth = Math.min(
            video.videoWidth,
            Math.max(240, Math.round(window.innerWidth * 0.75)));
        const targetHeight = Math.round(targetWidth * video.videoHeight / video.videoWidth);

        if (canvas.width !== targetWidth) {
            canvas.width = targetWidth;
        }
        if (canvas.height !== targetHeight) {
            canvas.height = targetHeight;
        }

        const ctx = canvas.getContext("2d", { willReadFrequently: true });
        ctx.drawImage(video, 0, 0, canvas.width, canvas.height);

        if (loading) {
            loading.hidden = true;
        }
        canvas.hidden = false;

        const imageData = ctx.getImageData(0, 0, canvas.width, canvas.height);
        const code = window.jsQR(imageData.data, imageData.width, imageData.height, {
            inversionAttempts: "dontInvert"
        });

        if (code && code.data) {
            drawLocation(ctx, code.location);

            const output = getElement("qr-output");
            const outputData = getElement("qr-output-data");
            if (output) {
                output.hidden = false;
            }
            if (outputData) {
                outputData.textContent = code.data;
            }

            const now = Date.now();
            if (code.data !== lastCode || now - lastCodeAt > 1500) {
                lastCode = code.data;
                lastCodeAt = now;
                if (dotNetRef) {
                    dotNetRef.invokeMethodAsync("OnQrCodeDetected", code.data)
                        .catch(() => { /* Circuit kurz weg - nächster Frame versucht es erneut */ });
                }
            }
        }
    }

    if (running && myGeneration === generation) {
        requestAnimationFrame(() => tick(myGeneration));
    }
}

export function start(ref) {
    stop();

    running = true;
    dotNetRef = ref;
    lastCode = null;
    lastCodeAt = 0;

    document.addEventListener("visibilitychange", handleVisibilityChange);

    const loading = getElement("qr-loading");
    const output = getElement("qr-output");
    const canvas = getElement("qr-canvas");

    if (loading) {
        loading.hidden = false;
        loading.textContent = "Kamera wird gestartet ...";
    }
    if (output) {
        output.hidden = true;
    }
    if (canvas) {
        canvas.hidden = true;
    }

    openCamera();
}

export function stop() {
    running = false;
    generation++;
    dotNetRef = null;
    document.removeEventListener("visibilitychange", handleVisibilityChange);
    cleanupStream();
}
