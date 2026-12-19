(() => {
    const svgNS = 'http://www.w3.org/2000/svg';

    let state = {
        subgraphs: [],
        nodes: [],
        edges: [],
        selectedKind: 'none',
        selectedID: null
    };
    let zoom = 1;
    let hoveredNodeID = null;
    let subgraphTitleBoxes = new Map();
    let subgraphClusterBoxes = new Map();
    let nodeBoxes = new Map();
    let edgeGeom = new Map();
    let renderCounter = 0;

    // Active drag operation: { mode: 'newEdge'|'reconnectTo'|'reconnectFrom', sourceNodeID?, edgeID?, origin: {x,y}, targetNodeID? }
    let drag = null;
    let dragLine = null;
    let lastNodeClick = { id: null, time: 0 };
    let lastEdgeClick = { id: null, time: 0 };
    let lastSubgraphClick = { id: null, time: 0 };
    let activeInlineInput = null;

    function post(message) {
        try {
            window.webkit?.messageHandlers?.mermaidEditor?.postMessage(message);
        } catch (_) {}
    }

    let lastSource = 'flowchart TD\n';

    function isDarkMode() {
        return Boolean(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
    }

    function initMermaid() {
        const dark = isDarkMode();
        mermaid.initialize({
            startOnLoad: false,
            securityLevel: 'strict',
            suppressErrorRendering: true,
            htmlLabels: false,
            maxTextSize: 32768,
            maxEdges: 350,
            secure: [
                'secure', 'securityLevel', 'startOnLoad', 'suppressErrorRendering',
                'htmlLabels', 'flowchart', 'maxTextSize', 'maxEdges'
            ],
            flowchart: { htmlLabels: false },
            fontFamily: 'system-ui, sans-serif',
            theme: 'base',
            themeVariables: dark ? {
                primaryColor: '#253956',
                primaryTextColor: '#e8f0fe',
                primaryBorderColor: '#5e8fd9',
                lineColor: '#8cb4ec',
                secondaryColor: '#223d34',
                tertiaryColor: '#453822',
                clusterBkg: '#272c35',
                clusterBorder: '#4c596e',
                titleColor: '#e4ebf5',
                edgeLabelBackground: '#262b33',
                textColor: '#e4ebf5'
            } : {
                primaryColor: '#deebff',
                primaryTextColor: '#172c49',
                primaryBorderColor: '#3d6bab',
                lineColor: '#446289',
                secondaryColor: '#e0f4ec',
                tertiaryColor: '#fff2d9'
            }
        });
    }

    function svgEl(tag, attrs = {}) {
        const el = document.createElementNS(svgNS, tag);
        for (const [k, v] of Object.entries(attrs)) {
            el.setAttribute(k, String(v));
        }
        return el;
    }

    function setError(message) {
        const banner = document.getElementById('error-banner');
        if (!banner) return;
        if (message) {
            banner.textContent = message;
            banner.hidden = false;
        } else {
            banner.textContent = '';
            banner.hidden = true;
        }
    }

    function clientToOverlay(clientX, clientY) {
        const overlay = document.getElementById('overlay');
        const rect = overlay.getBoundingClientRect();
        return {
            x: (clientX - rect.left) / zoom,
            y: (clientY - rect.top) / zoom
        };
    }

    function rectInOverlay(element, overlayRect) {
        const r = element.getBoundingClientRect();
        return {
            x: (r.left - overlayRect.left) / zoom,
            y: (r.top - overlayRect.top) / zoom,
            width: r.width / zoom,
            height: r.height / zoom
        };
    }

    function resolveNodeID(groupEl, knownIDs) {
        const dataID = groupEl.getAttribute('data-id');
        if (dataID && knownIDs.has(dataID)) return dataID;

        const rawID = groupEl.id || '';
        const match = rawID.match(/^flowchart-(.+)-\d+$/);
        if (match && knownIDs.has(match[1])) return match[1];

        for (const id of knownIDs) {
            if (rawID === id || rawID.includes(`-${id}-`)) return id;
        }
        return null;
    }

    function resolveEdgeID(pathEl, index, edges) {
        const rawID = pathEl.getAttribute('data-id') || pathEl.id || '';
        for (const edge of edges) {
            if (rawID && (rawID.startsWith(`L_${edge.from}_${edge.to}_`) || rawID.startsWith(`L-${edge.from}-${edge.to}-`))) {
                return edge.id;
            }
        }
        return edges[index]?.id ?? null;
    }

    function resolveSubgraphID(clusterEl, knownSGIDs) {
        const dataID = clusterEl.getAttribute('data-id');
        if (dataID && knownSGIDs.has(dataID)) return dataID;

        const rawID = clusterEl.id || '';
        if (knownSGIDs.has(rawID)) return rawID;

        const match = rawID.match(/^(?:flowchart-)?(.+?)(?:-\d+)?$/);
        if (match && knownSGIDs.has(match[1])) return match[1];

        for (const id of knownSGIDs) {
            if (rawID === id || rawID.includes(`-${id}-`) || rawID.endsWith(`-${id}`)) return id;
        }
        return null;
    }

    function measureGeometry(svg) {
        subgraphTitleBoxes = new Map();
        subgraphClusterBoxes = new Map();
        nodeBoxes = new Map();
        edgeGeom = new Map();
        const overlay = document.getElementById('overlay');
        const overlayRect = overlay.getBoundingClientRect();
        const knownIDs = new Set(state.nodes.map(n => n.id));
        const knownSGIDs = new Set((state.subgraphs || []).map(sg => sg.id));

        // Measure subgraph cluster bounds & title label boxes
        const clusters = svg.querySelectorAll('g.cluster');
        for (const cluster of clusters) {
            const sgID = resolveSubgraphID(cluster, knownSGIDs);
            if (!sgID) continue;
            const clusterRect = cluster.querySelector('rect') || cluster;
            const cBox = rectInOverlay(clusterRect, overlayRect);
            if (cBox.width > 0 && cBox.height > 0) {
                subgraphClusterBoxes.set(sgID, cBox);
            }
            const labelEl = cluster.querySelector('.cluster-label, text');
            if (labelEl) {
                const lBox = rectInOverlay(labelEl, overlayRect);
                if (lBox.width > 0 && lBox.height > 0) {
                    subgraphTitleBoxes.set(sgID, lBox);
                }
            }
            if (!subgraphTitleBoxes.has(sgID) && cBox.width > 0) {
                subgraphTitleBoxes.set(sgID, { x: cBox.x + 8, y: cBox.y + 4, width: Math.min(cBox.width - 16, 180), height: 24 });
            }
        }

        const nodeGroups = svg.querySelectorAll('g.node');
        for (const group of nodeGroups) {
            const id = resolveNodeID(group, knownIDs);
            if (!id) continue;
            const box = rectInOverlay(group, overlayRect);
            if (box.width > 0 && box.height > 0) {
                nodeBoxes.set(id, box);
            }
        }

        // Measure edge label boxes in Mermaid SVG with normalized text for accurate matching.
        const normalizeText = (s) => (s || '').replace(/\s+/g, ' ').trim();
        const edgeLabelEls = Array.from(svg.querySelectorAll('g.edgeLabel'));
        const edgeLabelEntries = edgeLabelEls.map(el => {
            const box = rectInOverlay(el, overlayRect);
            const text = normalizeText(el.textContent);
            return (box.width > 0 && box.height > 0 && text.length > 0) ? { box, text } : null;
        });

        const edgePaths = Array.from(svg.querySelectorAll('path.flowchart-link, g.edgePaths > path, g.edgePath path'));
        const usedEdgeIDs = new Set();
        const ctm = svg.getScreenCTM();
        const overlayCTM = overlay.getScreenCTM();
        let toOverlay = null;
        if (ctm && overlayCTM) {
            try {
                toOverlay = overlayCTM.inverse().multiply(ctm);
            } catch (_) {
                toOverlay = null;
            }
        }

        edgePaths.forEach((path, idx) => {
            const d = path.getAttribute('d');
            if (!d) return;
            let edgeID = resolveEdgeID(path, idx, state.edges);
            if (!edgeID || usedEdgeIDs.has(edgeID)) {
                const fallback = state.edges.find(e => !usedEdgeIDs.has(e.id));
                edgeID = fallback?.id ?? null;
            }
            if (!edgeID) return;
            usedEdgeIDs.add(edgeID);

            let start = null;
            let end = null;
            let mid = null;
            let transform = '';
            if (toOverlay) {
                transform = `matrix(${toOverlay.a} ${toOverlay.b} ${toOverlay.c} ${toOverlay.d} ${toOverlay.e} ${toOverlay.f})`;
            }
            try {
                const total = path.getTotalLength();
                const p0 = path.getPointAtLength(0);
                const pm = path.getPointAtLength(total / 2);
                const p1 = path.getPointAtLength(total);
                if (toOverlay) {
                    const pt0 = new DOMPoint(p0.x, p0.y).matrixTransform(toOverlay);
                    const ptm = new DOMPoint(pm.x, pm.y).matrixTransform(toOverlay);
                    const pt1 = new DOMPoint(p1.x, p1.y).matrixTransform(toOverlay);
                    start = { x: pt0.x, y: pt0.y };
                    mid = { x: ptm.x, y: ptm.y };
                    end = { x: pt1.x, y: pt1.y };
                } else {
                    start = { x: p0.x, y: p0.y };
                    mid = { x: pm.x, y: pm.y };
                    end = { x: p1.x, y: p1.y };
                }
            } catch (_) {}

            edgeGeom.set(edgeID, { d, transform, start, mid, end, labelBox: null });
        });

        // Match edge labels preferring exact text match (nearest among matches), then nearest midpoint fallback.
        const matchedLabels = new Set();
        for (const [edgeID, geom] of edgeGeom.entries()) {
            const edge = state.edges.find(e => e.id === edgeID);
            if (!edge || !edge.label || !geom.mid) continue;
            const targetText = normalizeText(edge.label);
            let bestIdx = -1;
            let bestScore = Infinity;
            edgeLabelEntries.forEach((entry, i) => {
                if (!entry || matchedLabels.has(i)) return;
                const cx = entry.box.x + entry.box.width / 2;
                const cy = entry.box.y + entry.box.height / 2;
                const dist = Math.hypot(cx - geom.mid.x, cy - geom.mid.y);
                const textPenalty = entry.text === targetText ? 0 : 100000;
                const score = textPenalty + dist;
                if (score < bestScore) {
                    bestScore = score;
                    bestIdx = i;
                }
            });
            if (bestIdx >= 0) {
                matchedLabels.add(bestIdx);
                geom.labelBox = edgeLabelEntries[bestIdx].box;
            }
        }
    }

    function hitTestNode(pt, excludeID = null) {
        for (const [id, box] of nodeBoxes.entries()) {
            if (id === excludeID) continue;
            const pad = 6;
            if (pt.x >= box.x - pad && pt.x <= box.x + box.width + pad &&
                pt.y >= box.y - pad && pt.y <= box.y + box.height + pad) {
                return id;
            }
        }
        return null;
    }

    function renderOverlay() {
        const overlay = document.getElementById('overlay');
        if (!overlay) return;
        overlay.replaceChildren();

        // 0. Subgraph title hit targets + selection ring (only title bar so interior nodes stay unobstructed)
        for (const [sgID, titleBox] of subgraphTitleBoxes.entries()) {
            const isSelected = state.selectedKind === 'subgraph' && state.selectedID === sgID;
            if (isSelected) {
                const cBox = subgraphClusterBoxes.get(sgID);
                if (cBox) {
                    overlay.appendChild(svgEl('rect', {
                        x: cBox.x - 2,
                        y: cBox.y - 2,
                        width: cBox.width + 4,
                        height: cBox.height + 4,
                        rx: 6,
                        ry: 6,
                        class: 'subgraph-ring'
                    }));
                }
            }
            const sgHit = svgEl('rect', {
                x: titleBox.x - 6,
                y: titleBox.y - 4,
                width: Math.max(titleBox.width + 12, 48),
                height: Math.max(titleBox.height + 8, 22),
                class: 'subgraph-hit'
            });
            sgHit.addEventListener('pointerdown', (e) => {
                e.stopPropagation();
                closeInlineEditor(true);
                const now = Date.now();
                const isDouble = lastSubgraphClick.id === sgID && (now - lastSubgraphClick.time) < 400;
                lastSubgraphClick = { id: sgID, time: isDouble ? 0 : now };
                lastNodeClick = { id: null, time: 0 };
                lastEdgeClick = { id: null, time: 0 };
                state.selectedKind = 'subgraph';
                state.selectedID = sgID;
                post({ type: 'select', kind: 'subgraph', id: sgID });
                renderOverlay();
                if (isDouble) {
                    openInlineSubgraphEditor(sgID);
                }
            });
            overlay.appendChild(sgHit);
        }

        // 1. Edge hit targets + selection highlight + edge label hit targets
        for (const [edgeID, geom] of edgeGeom.entries()) {
            const isSelected = state.selectedKind === 'edge' && state.selectedID === edgeID;
            if (isSelected) {
                overlay.appendChild(svgEl('path', {
                    d: geom.d,
                    class: 'edge-highlight',
                    transform: geom.transform
                }));
            }
            const selectEdge = (e) => {
                e.stopPropagation();
                closeInlineEditor(true);
                const now = Date.now();
                const isDouble = lastEdgeClick.id === edgeID && (now - lastEdgeClick.time) < 400;
                lastEdgeClick = { id: edgeID, time: isDouble ? 0 : now };
                lastNodeClick = { id: null, time: 0 };
                lastSubgraphClick = { id: null, time: 0 };
                state.selectedKind = 'edge';
                state.selectedID = edgeID;
                post({ type: 'select', kind: 'edge', id: edgeID });
                renderOverlay();
                if (isDouble) {
                    openInlineEdgeEditor(edgeID);
                }
            };
            const hit = svgEl('path', {
                d: geom.d,
                class: 'edge-hit',
                transform: geom.transform
            });
            hit.addEventListener('pointerdown', selectEdge);
            overlay.appendChild(hit);

            if (geom.labelBox) {
                const lHit = svgEl('rect', {
                    x: geom.labelBox.x - 4,
                    y: geom.labelBox.y - 3,
                    width: Math.max(geom.labelBox.width + 8, 28),
                    height: Math.max(geom.labelBox.height + 6, 18),
                    class: 'edge-label-hit'
                });
                lHit.addEventListener('pointerdown', selectEdge);
                overlay.appendChild(lHit);
            }
        }

        // 2. Node hit boxes, rings, drop targets, and connection ports
        for (const [nodeID, box] of nodeBoxes.entries()) {
            const isSelected = state.selectedKind === 'node' && state.selectedID === nodeID;
            const isHovered = hoveredNodeID === nodeID;
            const isDropTarget = drag && drag.targetNodeID === nodeID;

            if (isDropTarget) {
                overlay.appendChild(svgEl('rect', {
                    x: box.x - 5,
                    y: box.y - 5,
                    width: box.width + 10,
                    height: box.height + 10,
                    rx: 8,
                    ry: 8,
                    class: 'node-drop-target'
                }));
            } else if (isSelected) {
                overlay.appendChild(svgEl('rect', {
                    x: box.x - 4,
                    y: box.y - 4,
                    width: box.width + 8,
                    height: box.height + 8,
                    rx: 7,
                    ry: 7,
                    class: 'node-ring'
                }));
            }

            const hit = svgEl('rect', {
                x: box.x,
                y: box.y,
                width: box.width,
                height: box.height,
                class: 'node-hit'
            });
            hit.addEventListener('pointerenter', () => {
                if (!drag && hoveredNodeID !== nodeID) {
                    hoveredNodeID = nodeID;
                    renderOverlay();
                }
            });
            hit.addEventListener('pointerleave', (e) => {
                if (!drag && hoveredNodeID === nodeID) {
                    const related = e.relatedTarget;
                    if (!related || !related.classList?.contains('port-dot')) {
                        hoveredNodeID = null;
                        renderOverlay();
                    }
                }
            });
            hit.addEventListener('pointerdown', (e) => {
                e.stopPropagation();
                closeInlineEditor(true);
                const now = Date.now();
                const isDouble = lastNodeClick.id === nodeID && (now - lastNodeClick.time) < 400;
                lastNodeClick = { id: nodeID, time: isDouble ? 0 : now };
                lastEdgeClick = { id: null, time: 0 };
                state.selectedKind = 'node';
                state.selectedID = nodeID;
                post({ type: 'select', kind: 'node', id: nodeID });
                renderOverlay();
                if (isDouble) {
                    openInlineNodeEditor(nodeID);
                }
            });
            overlay.appendChild(hit);

            if ((isHovered || isSelected) && !drag) {
                const ports = [
                    { x: box.x + box.width / 2, y: box.y - 6 },
                    { x: box.x + box.width + 6, y: box.y + box.height / 2 },
                    { x: box.x + box.width / 2, y: box.y + box.height + 6 },
                    { x: box.x - 6, y: box.y + box.height / 2 }
                ];
                for (const p of ports) {
                    const dot = svgEl('circle', {
                        cx: p.x,
                        cy: p.y,
                        r: 5.5,
                        class: 'port-dot'
                    });
                    dot.addEventListener('pointerdown', (e) => {
                        e.stopPropagation();
                        e.preventDefault();
                        startDrag({
                            mode: 'newEdge',
                            sourceNodeID: nodeID,
                            origin: p
                        });
                    });
                    overlay.appendChild(dot);
                }
            }
        }

        // 3. Selected edge endpoint handles (for drag-to-reconnect)
        if (state.selectedKind === 'edge' && state.selectedID && !drag) {
            const geom = edgeGeom.get(state.selectedID);
            if (geom?.start && geom?.end) {
                const startHandle = svgEl('circle', {
                    cx: geom.start.x,
                    cy: geom.start.y,
                    r: 6,
                    class: 'edge-handle'
                });
                startHandle.addEventListener('pointerdown', (e) => {
                    e.stopPropagation();
                    e.preventDefault();
                    startDrag({
                        mode: 'reconnectFrom',
                        edgeID: state.selectedID,
                        origin: geom.end
                    });
                });
                overlay.appendChild(startHandle);

                const endHandle = svgEl('circle', {
                    cx: geom.end.x,
                    cy: geom.end.y,
                    r: 6,
                    class: 'edge-handle'
                });
                endHandle.addEventListener('pointerdown', (e) => {
                    e.stopPropagation();
                    e.preventDefault();
                    startDrag({
                        mode: 'reconnectTo',
                        edgeID: state.selectedID,
                        origin: geom.start
                    });
                });
                overlay.appendChild(endHandle);
            }
        }

        // 4. Live drag line preview
        if (drag && dragLine) {
            overlay.appendChild(dragLine);
        }
    }

    function closeInlineEditor(commit) {
        if (!activeInlineInput) return;
        const { input, messageType, id, original } = activeInlineInput;
        activeInlineInput = null;
        const nextValue = input.value;
        input.remove();
        if (commit && nextValue !== original) {
            post({ type: messageType, id, label: nextValue });
        }
    }

    globalThis.flushInlineEditor = () => {
        if (!activeInlineInput) return null;
        const { input, messageType, id, original } = activeInlineInput;
        activeInlineInput = null;
        const nextValue = input.value;
        input.remove();
        if (nextValue === original) return null;
        return { messageType, id, label: nextValue };
    };

    function openInlineEditor({ x, y, width, height, value, messageType, id }) {
        closeInlineEditor(true);
        const stage = document.getElementById('stage');
        if (!stage) return;

        const isMultiline = value.includes('\n');
        const input = document.createElement(isMultiline ? 'textarea' : 'input');
        if (!isMultiline) input.type = 'text';
        input.className = 'inline-node-input';
        input.value = value;
        const w = Math.max(width, isMultiline ? 160 : 120);
        const lineCount = isMultiline ? Math.max(2, value.split('\n').length) : 1;
        const h = Math.max(height, isMultiline ? lineCount * 22 + 12 : 30);
        // Stage has 40px padding matching overlay left/top.
        input.style.left = `${40 + x - w / 2}px`;
        input.style.top = `${40 + y - h / 2}px`;
        input.style.width = `${w}px`;
        input.style.height = `${h}px`;
        if (isMultiline) {
            input.style.resize = 'none';
            input.style.lineHeight = '1.35';
        }

        let isComposing = false;
        input.addEventListener('compositionstart', () => { isComposing = true; });
        input.addEventListener('compositionend', () => { isComposing = false; });
        input.addEventListener('pointerdown', (e) => { e.stopPropagation(); });
        input.addEventListener('click', (e) => { e.stopPropagation(); });
        input.addEventListener('dblclick', (e) => { e.stopPropagation(); });
        input.addEventListener('keydown', (e) => {
            e.stopPropagation();
            if (isComposing || e.isComposing) return;
            if (e.key === 'Enter' && !e.shiftKey) {
                e.preventDefault();
                closeInlineEditor(true);
            } else if (e.key === 'Escape') {
                e.preventDefault();
                closeInlineEditor(false);
            }
        });
        input.addEventListener('blur', () => {
            closeInlineEditor(true);
        });

        stage.appendChild(input);
        activeInlineInput = { input, messageType, id, original: value };
        requestAnimationFrame(() => {
            input.focus();
            input.select();
        });
    }

    function openInlineNodeEditor(nodeID) {
        const box = nodeBoxes.get(nodeID);
        const node = state.nodes.find(n => n.id === nodeID);
        if (!box || !node) return;
        openInlineEditor({
            x: box.x + box.width / 2,
            y: box.y + box.height / 2,
            width: box.width + 16,
            height: box.height,
            value: node.label,
            messageType: 'renameNodeLabel',
            id: nodeID
        });
    }

    function openInlineSubgraphEditor(sgID) {
        const box = subgraphTitleBoxes.get(sgID);
        const sg = (state.subgraphs || []).find(s => s.id === sgID);
        if (!box || !sg) return;
        openInlineEditor({
            x: box.x + box.width / 2,
            y: box.y + box.height / 2,
            width: Math.max(box.width + 24, 160),
            height: Math.max(box.height + 6, 30),
            value: sg.label,
            messageType: 'renameSubgraphLabel',
            id: sgID
        });
    }

    function openInlineEdgeEditor(edgeID) {
        const geom = edgeGeom.get(edgeID);
        const edge = state.edges.find(e => e.id === edgeID);
        if (!geom || !edge) return;
        const center = geom.labelBox
            ? { x: geom.labelBox.x + geom.labelBox.width / 2, y: geom.labelBox.y + geom.labelBox.height / 2 }
            : (geom.mid || geom.start || { x: 80, y: 80 });
        const width = geom.labelBox ? Math.max(geom.labelBox.width + 28, 120) : 140;
        openInlineEditor({
            x: center.x,
            y: center.y,
            width,
            height: 28,
            value: edge.label || '',
            messageType: 'renameEdgeLabel',
            id: edgeID
        });
    }

    function startDrag(info) {
        drag = { ...info, targetNodeID: null };
        dragLine = svgEl('line', {
            x1: info.origin.x,
            y1: info.origin.y,
            x2: info.origin.x,
            y2: info.origin.y,
            class: 'drag-line'
        });
        renderOverlay();
    }

    function updateDrag(clientX, clientY) {
        if (!drag || !dragLine) return;
        const pt = clientToOverlay(clientX, clientY);
        dragLine.setAttribute('x2', String(pt.x));
        dragLine.setAttribute('y2', String(pt.y));

        let excludeID = null;
        if (drag.mode === 'newEdge') {
            excludeID = drag.sourceNodeID;
        } else if (drag.edgeID) {
            const edge = state.edges.find(e => e.id === drag.edgeID);
            if (edge) {
                excludeID = drag.mode === 'reconnectTo' ? edge.from : edge.to;
            }
        }
        const hit = hitTestNode(pt, excludeID);
        if (hit !== drag.targetNodeID) {
            drag.targetNodeID = hit;
            renderOverlay();
        }
    }

    function finishDrag(cancelled = false) {
        if (!drag) return;
        const finished = drag;
        drag = null;
        dragLine = null;
        if (!cancelled && finished.targetNodeID) {
            if (finished.mode === 'newEdge') {
                post({ type: 'addEdge', from: finished.sourceNodeID, to: finished.targetNodeID });
            } else if (finished.mode === 'reconnectTo') {
                post({ type: 'reconnectEdge', id: finished.edgeID, to: finished.targetNodeID });
            } else if (finished.mode === 'reconnectFrom') {
                post({ type: 'reconnectEdge', id: finished.edgeID, from: finished.targetNodeID });
            }
        }
        renderOverlay();
    }

    function syncStageSizer() {
        const stage = document.getElementById('stage');
        const sizer = document.getElementById('stage-sizer');
        if (!stage || !sizer) return;
        sizer.style.width = `${Math.ceil(stage.offsetWidth * zoom)}px`;
        sizer.style.height = `${Math.ceil(stage.offsetHeight * zoom)}px`;
    }

    function applyZoom(next) {
        zoom = Math.max(0.25, Math.min(3.0, next));
        const stage = document.getElementById('stage');
        if (stage) {
            stage.style.transform = `scale(${zoom})`;
            syncStageSizer();
        }
        post({ type: 'zoomChanged', zoom });
    }

    globalThis.setEditorZoom = (value) => {
        applyZoom(value);
    };

    globalThis.updateEditorState = async (payload) => {
        state = {
            subgraphs: payload.subgraphs || [],
            nodes: payload.nodes || [],
            edges: payload.edges || [],
            selectedKind: payload.selectedKind || 'none',
            selectedID: payload.selectedID || null
        };
        const source = payload.source || 'flowchart TD\n';
        lastSource = source;
        const host = document.getElementById('diagram-host');
        const overlay = document.getElementById('overlay');

        if (!state.nodes.length) {
            host.replaceChildren();
            overlay.replaceChildren();
            overlay.setAttribute('width', '0');
            overlay.setAttribute('height', '0');
            syncStageSizer();
            setError(null);
            return { width: 0, height: 0 };
        }

        try {
            renderCounter += 1;
            const result = await mermaid.render(`editor-diagram-${renderCounter}`, source, host);
            host.innerHTML = result.svg;
            const svg = host.querySelector('svg');
            if (!svg) return null;
            const viewBox = svg.viewBox?.baseVal;
            if (viewBox && viewBox.width > 0 && viewBox.height > 0) {
                svg.setAttribute('width', String(Math.ceil(viewBox.width)));
                svg.setAttribute('height', String(Math.ceil(viewBox.height)));
            }
            svg.style.removeProperty('max-width');
            svg.style.display = 'block';
            await document.fonts.ready;

            const rect = svg.getBoundingClientRect();
            const width = rect.width / zoom;
            const height = rect.height / zoom;
            overlay.setAttribute('width', String(Math.ceil(width)));
            overlay.setAttribute('height', String(Math.ceil(height)));
            overlay.setAttribute('viewBox', `0 0 ${width} ${height}`);

            measureGeometry(svg);
            renderOverlay();
            syncStageSizer();
            setError(null);
            return { width, height };
        } catch (err) {
            setError(err?.message || String(err));
            return null;
        }
    };

    window.addEventListener('DOMContentLoaded', () => {
        initMermaid();
        if (window.matchMedia) {
            const mq = window.matchMedia('(prefers-color-scheme: dark)');
            mq.addEventListener('change', () => {
                initMermaid();
                if (state.nodes.length) {
                    globalThis.updateEditorState({ ...state, source: lastSource });
                }
            });
        }

        const viewport = document.getElementById('viewport');
        viewport.addEventListener('pointerdown', (e) => {
            if (drag || activeInlineInput) {
                if (activeInlineInput) closeInlineEditor(true);
                return;
            }
            state.selectedKind = 'none';
            state.selectedID = null;
            post({ type: 'select', kind: 'none' });
            renderOverlay();
        });
        viewport.addEventListener('dblclick', (e) => {
            if (e.target === viewport || e.target.id === 'stage-sizer' || e.target.id === 'stage' || e.target.id === 'diagram-host') {
                post({ type: 'addNode' });
            }
        });
        viewport.addEventListener('wheel', (e) => {
            if (e.ctrlKey || e.metaKey) {
                e.preventDefault();
                const factor = e.deltaY < 0 ? 1.1 : 1 / 1.1;
                applyZoom(zoom * factor);
            }
        }, { passive: false });

        window.addEventListener('pointermove', (e) => {
            if (drag) updateDrag(e.clientX, e.clientY);
        });
        window.addEventListener('pointerup', () => {
            if (drag) finishDrag(false);
        });
        window.addEventListener('pointercancel', () => {
            if (drag) finishDrag(true);
        });
        window.addEventListener('blur', () => {
            if (drag) finishDrag(true);
        });
        window.addEventListener('keydown', (e) => {
            if (activeInlineInput) return;
            if (e.key === 'Escape') {
                if (drag) {
                    finishDrag(true);
                } else {
                    state.selectedKind = 'none';
                    state.selectedID = null;
                    post({ type: 'select', kind: 'none' });
                    renderOverlay();
                }
            } else if ((e.key === 'Delete' || e.key === 'Backspace') && state.selectedKind !== 'none') {
                e.preventDefault();
                post({ type: 'deleteSelected' });
            }
        });

        post({ type: 'ready' });
    });
})();
