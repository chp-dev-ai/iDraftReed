(() => {
    let zoom = 1.0;
    let renderCounter = 0;
    let lastSource = '';
    let activeInlineInput = null;
    let composing = false;

    function post(message) {
        try {
            window.webkit?.messageHandlers?.mermaidUniversalEditor?.postMessage(message);
        } catch (_) {}
    }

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
                textColor: '#e4ebf5',
                actorBkg: '#253956',
                actorBorder: '#5e8fd9',
                actorTextColor: '#e8f0fe',
                signalColor: '#8cb4ec',
                signalTextColor: '#e4ebf5',
                labelBoxBkgColor: '#272c35',
                labelBoxBorderColor: '#4c596e',
                labelTextColor: '#e4ebf5'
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

    function closeInlineEditor(commit) {
        if (!activeInlineInput) return;
        const { input, oldText } = activeInlineInput;
        activeInlineInput = null;
        const nextValue = input.value;
        input.remove();
        if (commit && nextValue !== oldText) {
            post({ type: 'editText', oldText, newText: nextValue });
        }
    }

    function openInlineEditor(targetEl) {
        closeInlineEditor(true);
        const oldText = (targetEl.textContent || '').trim();
        if (!oldText) return;

        const stage = document.getElementById('stage');
        if (!stage) return;
        const stageRect = stage.getBoundingClientRect();
        const rect = targetEl.getBoundingClientRect();

        const input = document.createElement('input');
        input.type = 'text';
        input.className = 'inline-node-input';
        input.value = oldText;
        input.style.left = `${Math.max(4, (rect.left - stageRect.left) / zoom - 8)}px`;
        input.style.top = `${Math.max(4, (rect.top - stageRect.top) / zoom - 4)}px`;
        input.style.width = `${Math.max(120, rect.width / zoom + 24)}px`;
        input.style.height = `${Math.max(26, rect.height / zoom + 8)}px`;

        input.addEventListener('compositionstart', () => { composing = true; });
        input.addEventListener('compositionend', () => { composing = false; });
        input.addEventListener('keydown', (e) => {
            if (e.key === 'Enter' && !composing) {
                e.preventDefault();
                closeInlineEditor(true);
            } else if (e.key === 'Escape') {
                e.preventDefault();
                closeInlineEditor(false);
            }
        });
        input.addEventListener('blur', () => closeInlineEditor(true));

        stage.appendChild(input);
        activeInlineInput = { input, oldText };
        input.focus();
        input.select();
    }

    function bindSVGInteractions(svg) {
        let lastClickTime = 0;
        let lastClickTarget = null;
        for (const textEl of svg.querySelectorAll('text')) {
            textEl.style.cursor = 'pointer';
            textEl.addEventListener('click', (e) => {
                e.stopPropagation();
                const now = Date.now();
                if (lastClickTarget === textEl && now - lastClickTime < 420) {
                    lastClickTime = 0;
                    lastClickTarget = null;
                    openInlineEditor(textEl);
                    return;
                }
                lastClickTime = now;
                lastClickTarget = textEl;
                const txt = (textEl.textContent || '').trim();
                if (txt) post({ type: 'selectText', text: txt });
            });
        }
    }

    globalThis.setEditorZoom = (value) => {
        applyZoom(value);
    };

    globalThis.flushUniversalInlineEditor = () => {
        closeInlineEditor(true);
    };

    globalThis.updateUniversalDiagram = async (source) => {
        lastSource = source || '';
        const host = document.getElementById('diagram-host');
        if (!host) return null;

        try {
            renderCounter += 1;
            const result = await mermaid.render(`universal-diagram-${renderCounter}`, lastSource, host);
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

            bindSVGInteractions(svg);
            syncStageSizer();
            setError(null);
            return { ok: true };
        } catch (err) {
            setError(err?.message || String(err));
            return { ok: false };
        }
    };

    window.addEventListener('DOMContentLoaded', () => {
        initMermaid();
        if (window.matchMedia) {
            window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
                initMermaid();
                if (lastSource) globalThis.updateUniversalDiagram(lastSource);
            });
        }

        const viewport = document.getElementById('viewport');
        viewport.addEventListener('pointerdown', () => {
            if (activeInlineInput) closeInlineEditor(true);
        });
        viewport.addEventListener('wheel', (e) => {
            if (e.ctrlKey || e.metaKey) {
                e.preventDefault();
                const factor = e.deltaY < 0 ? 1.1 : 1 / 1.1;
                applyZoom(zoom * factor);
            }
        }, { passive: false });

        post({ type: 'ready' });
    });
})();
