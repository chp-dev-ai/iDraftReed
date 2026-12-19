globalThis.renderDiagram = async (source) => {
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
        themeVariables: {
            primaryColor: '#deebff',
            primaryTextColor: '#172c49',
            primaryBorderColor: '#3d6bab',
            lineColor: '#446289',
            secondaryColor: '#e0f4ec',
            tertiaryColor: '#fff2d9'
        }
    });

    const host = document.createElement('div');
    document.body.replaceChildren(host);
    const result = await mermaid.render('diagram', source, host);
    host.innerHTML = result.svg;
    const svg = host.querySelector('svg');
    const { width, height } = svg.viewBox.baseVal;
    if (!(width > 0 && height > 0)) return null;
    const scale = Math.min(1, 4096 / Math.max(width, height));
    svg.setAttribute('width', Math.ceil(width * scale));
    svg.setAttribute('height', Math.ceil(height * scale));
    svg.style.removeProperty('max-width');
    svg.style.display = 'block';
    await document.fonts.ready;
    const size = svg.getBoundingClientRect();
    return { width: size.width, height: size.height, svg: host.innerHTML };
};
