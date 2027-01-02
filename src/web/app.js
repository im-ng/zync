window.addEventListener('load', () => {
  const canvas = document.getElementById('screen');
  const ctx = canvas.getContext('2d', { alpha: false, desynchronized: true });
  const statusNode = document.getElementById('status');
  const errorNode = document.getElementById('error');
  const resumeNode = document.getElementById('resume');
  const fpsNode = document.getElementById('fps');
  const clipboardPasteNode = document.getElementById('clipboard-paste');
  const clipboardCopyNode = document.getElementById('clipboard-copy');
  const clipboardStatusNode = document.getElementById('clipboard-status');
  const clipboardAvailable = Boolean(
    window.isSecureContext && navigator.clipboard &&
    navigator.clipboard.readText && navigator.clipboard.writeText,
  );

  const scheme = location.protocol === 'https:' ? 'wss:' : 'ws:';
  const socket = new WebSocket(`${scheme}//${location.host}/ws`);
  socket.binaryType = 'arraybuffer';

  let frames = 0;
  let fpsFrames = 0;
  let fpsWindowStart = performance.now();
  let decoder = null;
  let decoderConfig = null;
  let waitingForKey = false;
  let pendingFrame = null;
  // Cap queued WebCodecs work so a slow decoder cannot accumulate decoded or
  // compressed frames without bound. The client asks for a fresh IDR and
  // restarts the decoder instead of dropping delta frames mid-stream.
  const maxDecodeQueue = 8;
  // Input is captured as soon as the page has focus. Clicking the canvas
  // only focuses it; it must not toggle capture, or every click that reaches
  // the remote desktop would turn input back off. Ctrl+Alt+Shift releases.
  let inputEnabled = true;
  const pressed = new Set();
  let pendingMove = null;
  let moveFrame = 0;
  let pendingRemoteClipboard = null;
  let clipboardStatusTimer = 0;

  function send(message) {
    if (socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify(message));
    }
  }

  function releaseAll() {
    for (const code of pressed) {
      send({ type: 'key', code, down: false });
    }
    pressed.clear();
  }

  function setStatus(text) {
    statusNode.textContent = text;
  }

  function showError(message) {
    errorNode.textContent = message;
    errorNode.hidden = false;
  }

  function setClipboardStatus(message, isError = false) {
    if (!clipboardStatusNode) return;
    clipboardStatusNode.textContent = message || '';
    clipboardStatusNode.classList.toggle('error', Boolean(isError));
    if (clipboardStatusTimer) {
      clearTimeout(clipboardStatusTimer);
      clipboardStatusTimer = 0;
    }
    if (message) {
      clipboardStatusTimer = setTimeout(() => {
        clipboardStatusNode.textContent = '';
        clipboardStatusNode.classList.remove('error');
        clipboardStatusTimer = 0;
      }, 6000);
    }
  }

  function setClipboardEnabled(enabled) {
    const usable = enabled && clipboardAvailable;
    clipboardPasteNode.disabled = !usable;
    clipboardCopyNode.disabled = !usable;
  }

  async function handleClipboardMessage(message) {
    if (message.action === 'value') {
      if (message.message) {
        pendingRemoteClipboard = null;
        setClipboardStatus(message.message, true);
        return;
      }
      if (typeof message.data !== 'string') {
        pendingRemoteClipboard = null;
        setClipboardStatus('Remote clipboard has no text.');
        return;
      }
      pendingRemoteClipboard = message.data;
      try {
        await navigator.clipboard.writeText(message.data);
        pendingRemoteClipboard = null;
        setClipboardStatus('Copied remote clipboard.');
      } catch (err) {
        setClipboardStatus(
          'Remote clipboard received. Click “Copy from remote” again to allow the browser to copy it.',
          true,
        );
      }
      return;
    }
    if (message.action === 'set') {
      if (message.ok) {
        setClipboardStatus('Clipboard sent to remote. Paste there with Ctrl+V or Cmd+V.');
      } else {
        setClipboardStatus(message.message || 'Could not set remote clipboard.', true);
      }
    }
  }

  async function copyRemoteClipboard() {
    if (!clipboardAvailable) {
      setClipboardStatus('Clipboard requires HTTPS and browser clipboard support.', true);
      return;
    }
    if (socket.readyState !== WebSocket.OPEN) {
      setClipboardStatus('Not connected to the desktop.', true);
      return;
    }
    if (pendingRemoteClipboard !== null) {
      try {
        await navigator.clipboard.writeText(pendingRemoteClipboard);
        pendingRemoteClipboard = null;
        setClipboardStatus('Copied remote clipboard.');
      } catch (err) {
        setClipboardStatus(`Could not copy: ${err.message}`, true);
      }
      return;
    }
    send({ type: 'clipboard', action: 'get' });
    setClipboardStatus('Reading remote clipboard…');
  }

  async function pasteToRemote() {
    if (!clipboardAvailable) {
      setClipboardStatus('Clipboard requires HTTPS and browser clipboard support.', true);
      return;
    }
    if (socket.readyState !== WebSocket.OPEN) {
      setClipboardStatus('Not connected to the desktop.', true);
      return;
    }
    try {
      const text = await navigator.clipboard.readText();
      if (new TextEncoder().encode(text).length > 32 * 1024) {
        setClipboardStatus('Clipboard text is too large (32 KiB limit).', true);
        return;
      }
      send({ type: 'clipboard', action: 'set', mime: 'text/plain', data: text });
      setClipboardStatus('Sending clipboard to remote…');
    } catch (err) {
      setClipboardStatus(`Could not read local clipboard: ${err.message}`, true);
    }
  }

  function updateFps(nowMs) {
    fpsFrames += 1;
    const elapsed = nowMs - fpsWindowStart;
    if (elapsed >= 500) {
      const fps = (fpsFrames * 1000) / elapsed;
      const text = `${fps.toFixed(0)} fps`;
      if (fpsNode) {
        fpsNode.textContent = text;
      }
      setStatus(`${canvas.width}x${canvas.height} · ${text}`);
      fpsFrames = 0;
      fpsWindowStart = nowMs;
    }
  }

  function present(nowMs) {
    if (pendingFrame) {
      ctx.drawImage(pendingFrame, 0, 0);
      pendingFrame.close();
      pendingFrame = null;
      frames += 1;
      updateFps(nowMs);
    }
    requestAnimationFrame(present);
  }
  requestAnimationFrame(present);

  function configureDecoder(codec, description) {
    if (typeof VideoDecoder === 'undefined') {
      showError('WebCodecs is unavailable; falling back to raw debug frames.');
      return;
    }
    decoderConfig = { codec, description };
    waitingForKey = false;
    // Capture can start after the page connects, in which case a second
    // `hello` arrives with the codec description. Replace the old decoder
    // rather than leaking it.
    if (decoder) {
      try {
        decoder.close();
      } catch (err) {
        console.info('zync: decoder close failed', err);
      }
      decoder = null;
    }
    if (pendingFrame) {
      pendingFrame.close();
      pendingFrame = null;
    }
    decoder = new VideoDecoder({
      output(frame) {
        if (canvas.width !== frame.displayWidth || canvas.height !== frame.displayHeight) {
          canvas.width = frame.displayWidth;
          canvas.height = frame.displayHeight;
        }
        // Present on the display's animation frame instead of drawing from
        // the decoder callback. This aligns updates with vsync and drops
        // stale intermediate frames when decode runs ahead of the display.
        if (pendingFrame) {
          pendingFrame.close();
        }
        pendingFrame = frame;
      },
      error(err) {
        showError(`Decoder error: ${err.message}`);
      },
    });
    const config = { codec, optimizeForLatency: true };
    if (description) {
      const bytes = Uint8Array.from(atob(description), (c) => c.charCodeAt(0));
      config.description = bytes;
    }
    try {
      decoder.configure(config);
    } catch (err) {
      showError(`Decoder setup failed: ${err.message}`);
      decoder = null;
    }
  }

  function restartDecoderForQueue() {
    if (!decoderConfig) {
      if (decoder) {
        try {
          decoder.close();
        } catch (err) {
          console.info('zync: decoder close failed', err);
        }
        decoder = null;
      }
      waitingForKey = true;
      send({ type: 'keyframe' });
      return;
    }
    configureDecoder(decoderConfig.codec, decoderConfig.description);
    waitingForKey = true;
    send({ type: 'keyframe' });
  }

  async function drawRaw(buffer) {
    const view = new DataView(buffer);
    const width = view.getUint32(4, false);
    const height = view.getUint32(8, false);
    const payload = buffer.slice(24);
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    const stream = new Blob([payload]).stream().pipeThrough(
      new DecompressionStream('deflate'),
    );
    const rgba = new Uint8ClampedArray(await new Response(stream).arrayBuffer());
    ctx.putImageData(new ImageData(rgba, width, height), 0, 0);
  }

  // Tile packets are self-contained deltas. Keep a short queue and, if the
  // browser cannot decode tiles as fast as they arrive, discard the backlog
  // and ask for one full refresh instead of retaining every packet.
  let tileQueue = [];
  let tileBusy = false;
  let tileWaitingForFull = false;
  const maxTileQueue = 2;

  async function drawTiles(buffer) {
    const view = new DataView(buffer);
    const width = view.getUint32(4, false);
    const height = view.getUint32(8, false);
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    let position = 24;
    if (buffer.byteLength < position + 4) return;
    const count = view.getUint32(position, false);
    position += 4;
    const tiles = [];
    for (let i = 0; i < count; i++) {
      if (position + 12 > buffer.byteLength) break;
      const x = view.getUint16(position, false);
      const y = view.getUint16(position + 2, false);
      const tileWidth = view.getUint16(position + 4, false);
      const tileHeight = view.getUint16(position + 6, false);
      const length = view.getUint32(position + 8, false);
      position += 12;
      if (position + length > buffer.byteLength) break;
      const blob = new Blob(
        [new Uint8Array(buffer, position, length)],
        { type: 'image/jpeg' },
      );
      position += length;
      tiles.push(createImageBitmap(blob).then((bitmap) => ({
        bitmap, x, y, tileWidth, tileHeight,
      })));
    }
    const decoded = await Promise.all(tiles);
    for (const tile of decoded) {
      ctx.drawImage(tile.bitmap, tile.x, tile.y, tile.tileWidth, tile.tileHeight);
      tile.bitmap.close();
    }
    frames += 1;
    updateFps(performance.now());
  }

  async function processTileQueue() {
    if (tileBusy) return;
    tileBusy = true;
    while (tileQueue.length > 0) {
      const item = tileQueue.shift();
      try {
        await drawTiles(item);
      } catch (err) {
        showError(`Could not draw tiles: ${err.message}`);
      }
    }
    tileBusy = false;
  }

  function enqueueTiles(buffer, full) {
    if (full) {
      tileQueue = [buffer];
      tileWaitingForFull = false;
    } else if (tileWaitingForFull) {
      return;
    } else if (tileQueue.length >= maxTileQueue) {
      tileQueue = [];
      tileWaitingForFull = true;
      send({ type: 'keyframe' });
      return;
    } else {
      tileQueue.push(buffer);
    }
    processTileQueue();
  }

  socket.addEventListener('message', async (event) => {
    if (typeof event.data === 'string') {
      const message = JSON.parse(event.data);
      switch (message.type) {
        case 'hello':
          canvas.width = message.width;
          canvas.height = message.height;
          setStatus(`${message.width}x${message.height} · ${message.video}`);
          if (message.video === 'h264' || message.video === 'vp9' || message.video === 'vp8') {
            configureDecoder(message.codec, message.description);
          } else if (message.video === 'tiles') {
            if (decoder) {
              try {
                decoder.close();
              } catch (err) {
                console.info('zync: decoder close failed', err);
              }
              decoder = null;
            }
            if (pendingFrame) {
              pendingFrame.close();
              pendingFrame = null;
            }
          }
          break;
        case 'ping':
          socket.send(JSON.stringify({ type: 'pong', t: message.t }));
          break;
        case 'status':
          if (message.message) showError(message.message);
          break;
        case 'clipboard':
          handleClipboardMessage(message);
          break;
        default:
          break;
      }
      return;
    }

    const view = new DataView(event.data);
    const format = view.getUint16(2, false);
    const keyframe = (view.getUint8(1) & 1) === 1;
    const pts = Number(view.getBigUint64(12, false));
    if (format === 2) {
      enqueueTiles(event.data, keyframe);
      return;
    }
    try {
      if ((format === 0 || format === 3 || format === 4) && decoder) {
        if (waitingForKey) {
          if (!keyframe) {
            return;
          }
          waitingForKey = false;
        } else if (decoder.decodeQueueSize > maxDecodeQueue) {
          restartDecoderForQueue();
          return;
        }
        decoder.decode(new EncodedVideoChunk({
          type: keyframe ? 'key' : 'delta',
          timestamp: pts,
          data: event.data.slice(24),
        }));
      } else {
        await drawRaw(event.data);
        frames += 1;
        updateFps(performance.now());
      }
    } catch (err) {
      showError(`Could not draw frame: ${err.message}`);
    }
  });

  socket.addEventListener('open', () => {
    setStatus('Connected');
    setClipboardEnabled(true);
    if (!clipboardAvailable) {
      setClipboardStatus('Clipboard requires HTTPS and browser clipboard support.', true);
    }
  });
  socket.addEventListener('close', (event) => {
    console.info('zync: WebSocket closed', event.code, event.reason, event.wasClean);
    setStatus('Disconnected');
    setClipboardEnabled(false);
    showError('Connection closed. Waiting for the desktop to come back…');
    // A GDM login ends the greeter process and starts the user session on
    // the same URL. Wait until the new server answers, then go to its login
    // page instead of leaving a dead viewer.
    let reconnecting = false;
    const probe = async () => {
      if (reconnecting) return;
      reconnecting = true;
      try {
        const response = await fetch(`/zync.png?reconnect=${Date.now()}`, {
          cache: 'no-store',
        });
        if (response.ok) {
          location.href = '/';
          return;
        }
      } catch (err) {
        // Server is between sessions; try again.
      }
      reconnecting = false;
      setTimeout(probe, 1500);
    };
    setTimeout(probe, 1500);
  });
  socket.addEventListener('error', () => showError('WebSocket error.'));

  resumeNode.addEventListener('click', () => setStatus('Sharing cannot be resumed yet.'));
  clipboardCopyNode.addEventListener('click', copyRemoteClipboard);
  clipboardPasteNode.addEventListener('click', pasteToRemote);

  canvas.addEventListener('click', () => {
    // Focus the canvas so keyboard events reach us, and re-enable input if
    // it was released. Never disable it here: this click also becomes a
    // remote desktop click.
    inputEnabled = true;
    canvas.focus();
    setStatus('Input active · Ctrl+Alt+Shift to release');
  });

  window.addEventListener('keydown', (event) => {
    if (event.ctrlKey && event.altKey && event.shiftKey) {
      inputEnabled = !inputEnabled;
      releaseAll();
      setStatus(inputEnabled ? 'Input captured' : 'Input released');
      event.preventDefault();
      return;
    }
    if (!inputEnabled) return;
    event.preventDefault();
    if (!pressed.has(event.code)) {
      pressed.add(event.code);
      send({ type: 'key', code: event.code, down: true });
    }
  });

  window.addEventListener('keyup', (event) => {
    if (!inputEnabled) return;
    event.preventDefault();
    if (pressed.delete(event.code)) {
      send({ type: 'key', code: event.code, down: false });
    }
  });

  window.addEventListener('blur', releaseAll);

  function flushMove() {
    if (moveFrame) {
      cancelAnimationFrame(moveFrame);
      moveFrame = 0;
    }
    if (pendingMove) {
      const move = pendingMove;
      pendingMove = null;
      send({ type: 'move', x: move.x, y: move.y });
    }
  }

  function queueMove(x, y) {
    pendingMove = { x, y };
    if (!moveFrame) {
      moveFrame = requestAnimationFrame(() => {
        moveFrame = 0;
        if (!pendingMove) return;
        const move = pendingMove;
        pendingMove = null;
        send({ type: 'move', x: move.x, y: move.y });
      });
    }
  }

  canvas.addEventListener('mousemove', (event) => {
    if (!inputEnabled) return;
    const rect = canvas.getBoundingClientRect();
    queueMove(
      (event.clientX - rect.left) / rect.width,
      (event.clientY - rect.top) / rect.height,
    );
  });

  canvas.addEventListener('mousedown', (event) => {
    if (!inputEnabled) return;
    flushMove();
    event.preventDefault();
    send({ type: 'button', button: event.button, down: true });
  });

  window.addEventListener('mouseup', (event) => {
    if (!inputEnabled) return;
    flushMove();
    send({ type: 'button', button: event.button, down: false });
  });

  canvas.addEventListener('wheel', (event) => {
    if (!inputEnabled) return;
    flushMove();
    event.preventDefault();
    send({ type: 'wheel', axis: event.deltaX !== 0 ? 1 : 0, steps: event.deltaY < 0 ? -1 : 1 });
  }, { passive: false });

  canvas.addEventListener('contextmenu', (event) => {
    if (inputEnabled) event.preventDefault();
  });
});
