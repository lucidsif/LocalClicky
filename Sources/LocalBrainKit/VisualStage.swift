//
//  VisualStage.swift
//  LocalBrainKit
//
//  Pure intent detection, prompt, streaming parser, and offline HTML sandbox
//  for Phase 2 interactive SVG/CSS/Canvas2D visual explanations.
//

import Foundation

public enum VisualStageIntent {
    private static let screenMarkingCues: [String] = [
        #"\baround\s+(?:this|that|it|(?:the|my)\s+(?:[a-z]+\s+)?(?:button|menu|icon|field|tab|link|element|error|title|total|price|word|text))\b"#,
        #"\b(?:this|that|the)\s+(?:button|menu|icon|field|tab|link|element)\b"#,
        #"\bto\s+the\s+(?:[a-z]+\s+)?(?:menu|button|icon|gear)\b"#,
        #"\bsettings\s+gear\b"#,
    ]

    private static let staticTemplatePatterns: [String] = [
        #"\bti[ck]{1,2}[ -]?ta[ck]{1,2}(?:[ -]?toes?)?\b"#,
        #"\bnoughts\s+and\s+crosses\b"#,
        #"\bsmiley(?:\s+face)?\b"#,
        #"\bhappy\s+face\b"#,
        #"\bcheck\s*mark\b"#,
        #"\b(?:a|an|the)\s+(?:star|cross)\b"#,
    ]

    private static let explicit2DPatterns: [String] = [
        #"\b2d\b"#,
        #"\btwo[\s-]dimensional\b"#,
        #"\bflat\s+diagram\b"#,
        #"\bin\s+2d\b"#,
    ]

    private static let explicit3DPatterns: [String] = [
        #"\b3d\b"#,
        #"\bthree[\s-]dimensional\b"#,
        #"\bin\s+3d\b"#,
    ]

    private static let direct3DVisualNounPattern =
        #"\b(?:3d|three[\s-]dimensional)\s+(?:models?|visualizations?|visualisations?|views?|diagrams?|renders?|renderings?|scenes?|cutaways?|sketches?|drawings?|animations?|simulations?|sculpts?|sculptures?|figures?)\s+of\b"#

    private static let threeDGeometryPatterns: [String] = [
        // Mathematical & spatial geometry
        #"\bcubes?\b"#,
        #"\bspheres?\b"#,
        #"\btorus\b"#,
        #"\bpyramids?\b"#,
        #"\bcylinders?\b"#,
        #"\bcones?\b"#,
        #"\bpolyhedr(?:on|a)\b"#,
        #"\bheli(?:x|ces)\b"#,
        #"\bdna\b"#,
        #"\bmolecules?\b"#,
        #"\batoms?\b"#,
        #"\bsolar\s+system\b"#,
        #"\bplanets?\b"#,
        #"\bglobes?\b"#,
        #"\bterrains?\b"#,
        #"\bsurface\s+plots?\b"#,
        #"\bloss\s+landscapes?\b"#,
        #"\bgradient\s+descent\b"#,
        #"\bsaddle\s+points?\b"#,
        #"\bquaternions?\b"#,
        #"\bmeshes?\b"#,
        #"\bwireframes?\b"#,
        #"\beigenvectors?\b"#,
        #"\bmatrix\s+transform(?:ation)?s?\b"#,
        #"\b3d\s+vectors?\b"#,
        #"\borbit(?:s|al|ing)?\b"#,
        // Mechanical & aerospace assemblies
        #"\bv[468]\b"#,
        #"\bv1[02]\b"#,
        #"\bengines?\b"#,
        #"\bpistons?\b"#,
        #"\bcrankshafts?\b"#,
        #"\bcamshafts?\b"#,
        #"\bturbines?\b"#,
        #"\bjet\s+engines?\b"#,
        #"\bmotors?\b"#,
        #"\bgears?\b"#,
        #"\bgearbox\b"#,
        #"\btransmissions?\b"#,
        #"\bdiff(?:erential)?\b"#,
        #"\brotors?\b"#,
        #"\bpropellers?\b"#,
        #"\brockets?\b"#,
        #"\bthrusters?\b"#,
        #"\bf-?35\b"#,
        #"\bairplanes?\b"#,
        #"\baircraft\b"#,
        #"\bhelicopters?\b"#,
        #"\bmechanisms?\b"#,
        #"\bclockwork\b"#,
        #"\brobotic\s+arms?\b"#,
        // Anatomical & biological structures
        #"\bhearts?\b"#,
        #"\bbrains?\b"#,
        #"\blungs?\b"#,
        #"\bskeletons?\b"#,
        #"\bcells?\b"#,
        #"\bmitochondria\b"#,
        #"\bneurons?\b"#,
        #"\bviruses?\b"#,
        #"\bproteins?\b"#,
        #"\bribosomes?\b"#,
        // Hardware, cutaways & physical phenomena
        #"\bcutaways?\b"#,
        #"\bcross[- ]?sections?\b"#,
        #"\bexploded\s+views?\b"#,
        #"\btransistors?\b"#,
        #"\bcpus?\b"#,
        #"\bgpus?\b"#,
        #"\bbatter(?:y|ies)\b"#,
        #"\bsolar\s+panels?\b"#,
        #"\btelescopes?\b"#,
        #"\bmicroscopes?\b"#,
        #"\bspeakers?\b"#,
        #"\bbridges?\b"#,
        #"\bvolcan(?:o|oes)\b"#,
        #"\bblack\s+holes?\b"#,
        #"\bgalax(?:y|ies)\b"#,
        #"\bmagnetic\s+fields?\b"#,
        #"\belectric\s+fields?\b"#,
    ]

    private static let simulationDomainPatterns: [String] = [
        #"\bphysics\b"#,
        #"\bsprings?\b"#,
        #"\bpendulums?\b"#,
        #"\bgravity\b"#,
        #"\borbit(?:s|al|ing)?\b"#,
        #"\bwaves?\b"#,
        #"\bsine\b"#,
        #"\bcosine\b"#,
        #"\bfourier\b"#,
        #"\bsort\b(?!\s+of\b)"#,
        #"\bsorting\b"#,
        #"\bquicksort\b"#,
        #"\bmergesort\b"#,
        #"\bbubblesort\b"#,
        #"\bbubble\s+sort\b"#,
        #"\bmerge\s+sort\b"#,
        #"\bquick\s+sort\b"#,
        #"\bbinary\s+search\b"#,
        #"\bdijkstra(?:'s)?\b"#,
        #"\bgraphs?\b"#,
        #"\bplots?\b"#,
        #"\bcurves?\b"#,
        #"\beas(?:e|ing)\b"#,
        #"\bbezier\b"#,
        #"\b3d\b"#,
        #"\bthree[\s-]dimensional\b"#,
        #"\bin\s+3d\b"#,
        #"\bcubes?\b"#,
        #"\bspheres?\b"#,
        #"\btorus\b"#,
        #"\bpyramids?\b"#,
        #"\bcylinders?\b"#,
        #"\bcones?\b"#,
        #"\bpolyhedr(?:on|a)\b"#,
        #"\bheli(?:x|ces)\b"#,
        #"\bdna\b"#,
        #"\bmolecules?\b"#,
        #"\batoms?\b"#,
        #"\bsolar\s+system\b"#,
        #"\bplanets?\b"#,
        #"\bglobes?\b"#,
        #"\bterrains?\b"#,
        #"\bsurface\s+plots?\b"#,
        #"\bloss\s+landscapes?\b"#,
        #"\bgradient\s+descent\b"#,
        #"\bsaddle\s+points?\b"#,
        #"\bquaternions?\b"#,
        #"\bmeshes?\b"#,
        #"\bwireframes?\b"#,
        #"\beigenvectors?\b"#,
        #"\bmatrix\s+transform(?:ation)?s?\b"#,
        #"\bmatrix\b"#,
        #"\bvectors?\b"#,
        #"\bneural\b"#,
        #"\battention\b"#,
        #"\bbackprop(?:agation)?\b"#,
        #"\bfluid\b"#,
        #"\bparticles?\b"#,
        #"\binterference\b"#,
        #"\boscillat[a-z]*\b"#,
        #"\bbounc(?:e|es|ing)\b"#,
        #"\btrajector(?:y|ies)\b"#,
        #"\bprojectiles?\b"#,
        #"\bdiffusion\b"#,
        #"\bcellular\s+automata\b"#,
        #"\bgame\s+of\s+life\b"#,
        #"\bfractals?\b"#,
        #"\bmandelbrot\b"#,
        // Mechanical & aerospace
        #"\bv[468]\b"#,
        #"\bv1[02]\b"#,
        #"\bengines?\b"#,
        #"\bpistons?\b"#,
        #"\bcrankshafts?\b"#,
        #"\bcamshafts?\b"#,
        #"\bturbines?\b"#,
        #"\bjet\s+engines?\b"#,
        #"\bmotors?\b"#,
        #"\bgears?\b"#,
        #"\bgearbox\b"#,
        #"\btransmissions?\b"#,
        #"\bdiff(?:erential)?\b"#,
        #"\brotors?\b"#,
        #"\bpropellers?\b"#,
        #"\brockets?\b"#,
        #"\bthrusters?\b"#,
        #"\bf-?35\b"#,
        #"\bairplanes?\b"#,
        #"\baircraft\b"#,
        #"\bhelicopters?\b"#,
        #"\bmechanisms?\b"#,
        #"\bclockwork\b"#,
        #"\brobotic\s+arms?\b"#,
        // Anatomical & biological (bare "heart" kept guarded so "draw/illustrate how a heart pumps blood" stays .screenSketch)
        #"\bhuman\s+hearts?\b"#,
        #"\bheart\s+(?:cutaway|anatomy|model|chambers?|valves?)\b"#,
        #"\bbrains?\b"#,
        #"\blungs?\b"#,
        #"\bskeletons?\b"#,
        #"\bcells?\b"#,
        #"\bmitochondria\b"#,
        #"\bneurons?\b"#,
        #"\bviruses?\b"#,
        #"\bproteins?\b"#,
        #"\bribosomes?\b"#,
        // Hardware, cutaways & physical phenomena
        #"\bcutaways?\b"#,
        #"\bcross[- ]?sections?\b"#,
        #"\bexploded\s+views?\b"#,
        #"\btransistors?\b"#,
        #"\bcpus?\b"#,
        #"\bgpus?\b"#,
        #"\bbatter(?:y|ies)\b"#,
        #"\bsolar\s+panels?\b"#,
        #"\btelescopes?\b"#,
        #"\bmicroscopes?\b"#,
        #"\bspeakers?\b"#,
        #"\bbridges?\b"#,
        #"\bvolcan(?:o|oes)\b"#,
        #"\bblack\s+holes?\b"#,
        #"\bgalax(?:y|ies)\b"#,
        #"\bmagnetic\s+fields?\b"#,
        #"\belectric\s+fields?\b"#,
    ]

    private static let visualVerbPatterns: [String] = [
        #"\bvisualize\b"#,
        #"\bvisualise\b"#,
        #"\bexplain\s+(?:.*?\s+)?visually\b"#,
        #"\bshow\s+(?:me\s+)?visually\b"#,
        #"\bdraw\b"#,
        #"\bsketch\b"#,
        #"\bdiagram\b"#,
        #"\billustrate\b"#,
        #"\bmap\s+out\b"#,
    ]

    private static let threeDDisplayVerbPattern = #"\b(?:show|render|display|model|plot|graph|build|create|make|generate|produce|sculpt|design|rotate|spin)\b|\bdo\s+(?:a|an|the|me\s+a|me\s+an|me\s+the)\b|\bgive\s+me\b"#

    private static let plainQuestionPrefixes: [String] = [
        "what is ", "what's ", "whats ", "what are ", "what does ", "what do ",
        "how does ", "how do ", "define ", "explain ",
    ]

    /// True ONLY when the transcript explicitly asks for a visual simulation or animation
    /// (direct `simulate`/`simulation of`/`animate` verbs, explicit visual verbs paired
    /// with a dynamic/simulation domain keyword, or explicit 3D visual requests).
    /// Plain questions and standard step diagrams return false.
    public static func wantsSimulation(_ transcript: String) -> Bool {
        let text = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        // Never hijack screen-marking turns ("animate around the button", "draw on this button").
        if screenMarkingCues.contains(where: { matches($0, in: text) }) {
            return false
        }

        // Ignore non-drawing idioms such as "draw attention to ..." or "draw conclusions".
        if matches(#"\bdraw\s+(?:up|conclusions?|attention)\b"#, in: text),
           !matches(#"\b(?:simulate|simulation\s+of|animate|visualize|visualise)\b"#, in: text) {
            return false
        }

        let hasDomainKeyword = simulationDomainPatterns.contains(where: { matches($0, in: text) })

        // Simple static template figures ("animate tic tac toe", "animate a star") stay on
        // the native SwiftUI sketch path unless paired with a simulation domain keyword.
        if !hasDomainKeyword, staticTemplatePatterns.contains(where: { matches($0, in: text) }) {
            return false
        }

        // Plain informational questions stay `.text` unless explicitly asking for a visual
        // explanation ("explain easing curves visually").
        let hasExplicitVisually = matches(#"\b(?:explain|show(?:\s+me)?)\s+(?:.*?\s+)?visually\b"#, in: text)
        if !hasExplicitVisually, plainQuestionPrefixes.contains(where: { text.hasPrefix($0) }) {
            return false
        }

        let hasExplicit2D = explicit2DPatterns.contains(where: { matches($0, in: text) })
        let hasExplicit3D = explicit3DPatterns.contains(where: { matches($0, in: text) })
        let hasDirectSimVerb = matches(#"\bsimulate\b|\bsimulation\s+of\b|\banimate\b"#, in: text)

        // Explicit 2D sketch/diagram override ("sketch a V8 engine in 2D", "draw a heart in 2D")
        // routes cleanly to native 2D hand-drawn `.screenSketch` unless a simulation verb is used.
        if hasExplicit2D, !hasExplicit3D, !hasDirectSimVerb,
           matches(#"\b(?:draw|sketch|diagram|illustrate|map\s+out)\b"#, in: text) {
            return false
        }

        // Direct simulation / animation verbs.
        if hasDirectSimVerb {
            return true
        }

        // Explicit 3D visual requests for ANY object (e.g., "show me a 3D house", "sketch a 3D guitar",
        // "draw a car in 3D", "make a 3D tree", "build a 3D model of a chair", "3D visualization of a bicycle").
        if hasExplicit3D,
           !matches(#"\bshow(?:\s+me)?\s+where\b"#, in: text),
           (visualVerbPatterns.contains(where: { matches($0, in: text) })
                || matches(threeDDisplayVerbPattern, in: text)
                || matches(direct3DVisualNounPattern, in: text)) {
            return true
        }

        // Explicit visual verb + simulation domain keyword.
        if hasDomainKeyword, visualVerbPatterns.contains(where: { matches($0, in: text) }) {
            return true
        }

        // "visualize/visualise a heart" triggers 3D anatomy while "draw/illustrate how a heart pumps blood" stays .screenSketch.
        if matches(#"\b(?:visualize|visualise)\b"#, in: text), matches(#"\bhearts?\b"#, in: text) {
            return true
        }

        // Physical / 3D "how ... looks" or "show (me) how ... works/looks/hovers" requests.
        let has3DGeometry = threeDGeometryPatterns.contains(where: { matches($0, in: text) })
        if has3DGeometry {
            let hasHowLooks = matches(#"\bhow\s+(?:a|an|the)?\s*.*\blooks?\b"#, in: text)
            let hasVisualOrShowVerb = matches(#"\b(?:show(?:\s+me)?|visualize|visualise|sketch|draw|illustrate)\b"#, in: text)
            if hasHowLooks && hasVisualOrShowVerb {
                return true
            }
            if matches(#"\bshow(?:\s+me)?\s+how\b"#, in: text),
               !matches(#"\bshow(?:\s+me)?\s+where\b"#, in: text) {
                return true
            }
        }

        return false
    }

    /// True when the transcript triggers `.visualStage` AND asks for an explicit 3D scene,
    /// geometry, mathematical surface, or orbital/spatial visualization.
    public static func wants3D(_ transcript: String) -> Bool {
        guard wantsSimulation(transcript) else { return false }
        let text = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicit3D = explicit3DPatterns.contains(where: { matches($0, in: text) })
        if explicit2DPatterns.contains(where: { matches($0, in: text) }), !hasExplicit3D {
            return false
        }
        if hasExplicit3D {
            return true
        }
        return threeDGeometryPatterns.contains(where: { matches($0, in: text) })
    }

    /// True when the user asks to close or dismiss an active visual stage window.
    public static func wantsClose(_ transcript: String) -> Bool {
        let text = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(?:please\s+|can you\s+|could you\s+)?(?:close|dismiss|hide)\s+(?:that|this|it|the\s+(?:stage|visual|animation|simulation))(?:\s+(?:please|now|for me))?[\s.!?]*$"#
        return matches(pattern, in: text)
    }

    /// Extracts a clean short title (max 48 chars) stripping leading command words.
    public static func title(from transcript: String) -> String {
        var cleaned = transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let leadingPatterns: [String] = [
            #"^(?:hey|ok|okay|please)\b[,:\s]*"#,
            #"^(?:can|could|would|will)\s+you\b[,:\s]*"#,
            #"^(?:i\s+(?:want|would\s+like)\s+(?:you\s+)?to)\b[,:\s]*"#,
            #"^(?:show\s+me\s+visually|explain\s+visually|show\s+visually)\b[,:\s]*"#,
            #"^(?:show\s+me|give\s+me|explain|show)\b[,:\s]*"#,
            #"^(?:a\s+)?simulation\s+of\b[,:\s]*"#,
            #"^(?:animate|simulate|visualize|visualise|illustrate|diagram|map\s+out|draw\s+out|draw|sketch\s+out|sketch)\b[,:\s]*"#,
            #"^(?:how\s+to|how\s+do|how\s+does|how)\b[,:\s]*"#,
            #"^(?:of|a|an|the)\b[,:\s]*"#,
            #"\bvisually$"#,
            #"\bfor\s+me$"#,
        ]

        var changed = true
        while changed {
            changed = false
            for pattern in leadingPatterns {
                let updated = cleaned.replacingOccurrences(
                    of: pattern,
                    with: "",
                    options: [.regularExpression, .caseInsensitive]
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if updated != cleaned {
                    cleaned = updated
                    changed = true
                }
            }
        }

        cleaned = cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else { return "Interactive Visual" }

        let capitalized = cleaned.prefix(1).uppercased() + cleaned.dropFirst()
        if capitalized.count <= 48 {
            return capitalized
        }
        let truncated = String(capitalized.prefix(47)).trimmingCharacters(in: .whitespacesAndNewlines)
        return truncated + "…"
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}

public enum VisualStagePrompts {
    public static let systemPrompt = """
        you are localclicky building a 100% offline interactive visual explanation.
        output format (strict):
        1. first line: `[SAY]` followed by 1 or 2 concise, lowercase spoken sentences explaining what the visual demonstrates. plain text only: no markdown, no emojis, no backticks.
        2. second line: `[STAGE]` followed on the next line by a self-contained HTML fragment using `<style>`, `<svg viewBox="0 0 640 360">`, and/or `<canvas id="stage" width="640" height="360"></canvas>` with optional inline `<script>`.

        rules:
        - 100% offline: zero external URLs or CDNs, zero `<script src=...>`, zero `<link href=...>`, zero `@import`, zero `fetch`, zero `XMLHttpRequest`, zero `WebSocket`.
        - do not wrap output in markdown code fences.
        - dark glass palette: background `#0d131e`, primary text `#e8edf5`, secondary text `#9fb0c7`, blue `#58a6ff`, green `#5ce0a8`, amber `#ffc757`, coral `#ff7e8a`, violet `#c49bff`.
        - fit inside 640x360 with clean spacing, crisp readable labels (`system-ui, sans-serif`, >= 12px), and smooth looping animation via CSS `@keyframes` or `requestAnimationFrame(tick)` using the timestamp argument.
        - for organic hand-drawn SVG diagrams or sketches, use the built-in offline `window.LCInk` helper (`LCInk.line/rect/circle/arrow` for hand-drawn SVG path `d` strings + `LCInk.animateStroke(el, durationMs, delayMs)` to draw strokes fluidly).

        example:
        [SAY] watch how a sine wave traces the vertical height of a point moving around the unit circle.
        [STAGE]
        <style>
          .wrap { width: 640px; height: 360px; background: #0d131e; color: #e8edf5; font-family: system-ui, sans-serif; }
        </style>
        <div class="wrap">
          <canvas id="stage" width="640" height="360"></canvas>
        </div>
        <script>
          const c = document.getElementById('stage').getContext('2d');
          function draw(t) {
            const phase = t * 0.002;
            c.clearRect(0, 0, 640, 360);
            c.strokeStyle = '#58a6ff';
            c.lineWidth = 2;
            c.beginPath();
            for (let x = 0; x < 360; x++) {
              const y = 180 - Math.sin(phase + x * 0.03) * 70;
              if (x === 0) c.moveTo(240 + x, y); else c.lineTo(240 + x, y);
            }
            c.stroke();
            requestAnimationFrame(draw);
          }
          requestAnimationFrame(draw);
        </script>
        """

    public static let systemPrompt3D = """
        you are localclicky building a 100% offline, hardware-accelerated WebGL 3D visual explanation using the built-in `window.LC3D` engine.
        output format (strict):
        1. first line: `[SAY]` followed by 1 or 2 concise, lowercase spoken sentences explaining what the 3D scene demonstrates. plain text only: no markdown, no emojis, no backticks.
        2. second line: `[STAGE]` followed on the next line by a self-contained HTML fragment containing `<canvas id="stage3d" style="width:100%;height:100%;display:block"></canvas>` and an inline `<script>` calling `window.LC3D.createScene('stage3d', ...)`.

        rules:
        - 100% offline: zero external libraries, CDNs, or URLs, zero `<script src=...>`, zero `<link href=...>`, zero `@import`, zero `fetch`, zero `XMLHttpRequest`, zero `WebSocket`.
        - do not wrap output in markdown code fences.
        - dark glass palette: background `#0d131e`, primary text `#e8edf5`, secondary text `#9fb0c7`, blue `#58a6ff`, amber `#ffc757`, green `#5ce0a8`, coral `#ff7e8a`, violet `#c49bff`, steel `#8b9bb4`, copper `#e08b5a`, gold `#f0c259`.
        - create scene: `window.LC3D.createScene('stage3d', { yaw: 0.65, pitch: 0.42, distance: 7.5, fov: 46, autoRotate: 0.3, dragOrbit: true, zoom: true, style: 'shaded' })` (styles: `'shaded'`, `'sketchy'`, `'glass'`).
        - hierarchical assemblies: `const grp = scene.createGroup({ pos, rot, scale })` with `grp.add(child)` or pass `parent: grp` to any `add*` call so multi-part mechanisms pivot and move together cleanly.
        - built-in 3D primitives (all accept `pos`, `rot`, `scale`, `color`, `opacity`, `metalness` 0..1, `roughness` 0.08..1, `emissive`, `emissiveIntensity`, `doubleSided`, `wireframe`, `style`, `parent`; every handle supports `.setPosition(x,y,z)`, `.setRotation(rx,ry,rz)`, `.setScale(s)`, `.setColor(hex)`, `.setOpacity(a)`, `.setEmissive(hex, intensity)`, `.setVisible(bool)`):
          - `scene.addBox({ width, height, depth, pos, rot, color, metalness, roughness, opacity, parent })` (and `scene.addCube({ size, ... })`)
          - `scene.addSphere({ radius, segments, pos, color, metalness, roughness, opacity, emissive, parent })`
          - `scene.addCylinder({ radius, radiusTop, radiusBottom, height, segments, pos, rot, color, metalness, roughness, opacity, parent })`
          - `scene.addCone({ radius, height, segments, pos, rot, color, metalness, roughness, opacity, parent })`
          - `scene.addTorus({ radius, tube, radialSegments, tubularSegments, pos, rot, color, metalness, roughness, opacity, parent })`
          - `scene.addGear({ radius, teeth, thickness, holeRadius, pos, rot, color, metalness, roughness, opacity, parent })`
          - `scene.addCapsule({ radius, length, segments, pos, rot, color, metalness, roughness, opacity, parent })`
          - `scene.addTube({ points, fn, segments, radius, radialSegments, closed, color, metalness, roughness, opacity, parent })`
          - `scene.addPlane({ width, depth, pos, rot, color, opacity, parent })`
          - `scene.addGrid({ size, divisions, y, color })`
          - `scene.addAxes({ length, labels })`
          - `scene.addVector({ from, to, color, label, radius })`
          - `scene.addCurve3D({ points, fn, segments, color, width, closed, dashed })`
          - `scene.addSurface({ fn: (x, z, t) => y, xRange, zRange, steps, colorMode: 'height' | 'solid', color, wireframe })`
          - `scene.addLabel3D({ text, pos, color, parent })`
        - built-in interactive HUD controls (1-line, bottom-left overlay):
          - `scene.addToggle('Cutaway', true, (on) => { ... })`
          - `scene.addSlider('Speed', 0.2, 2.5, 1.0, (v) => { ... }, 0.1)`
        - animate smoothly with `scene.onUpdate((t, dt) => { ... })` so pause, speed, replay, and drag-to-orbit all stay in sync.

        3d visual craft checklist:
        - compose real multi-part hierarchical assemblies using `scene.createGroup(...)`, never 2 or 3 isolated floating boxes.
        - build primitives in logical assembly order (base/frame first -> core mechanism -> details -> callout labels) with clean, readable literal configs so live streaming sketches the model in a natural sequence.
        - use realistic metallic materials (`metalness: 0.75, roughness: 0.25`) for mechanical parts, translucent cutaway housings (`opacity: 0.22`) so internal moving pistons, gears, valves, or chambers stay clearly visible, and animated `emissive` accents for combustion flashes, sparks, energy, or signals.
        - add 3 to 6 crisp `scene.addLabel3D` callouts on the major parts and 1 or 2 useful HUD controls (`scene.addToggle` for cutaway or labels, `scene.addSlider` for speed/RPM/phase).

        example:
        [SAY] watch gradient descent roll down a 3d loss landscape toward the minimum while you can drag to orbit the surface.
        [STAGE]
        <canvas id="stage3d" style="width:100%;height:100%;display:block"></canvas>
        <script>
          const scene = window.LC3D.createScene('stage3d', { yaw: 0.72, pitch: 0.48, distance: 8.2, autoRotate: 0.28, style: 'shaded' });
          scene.addGrid({ size: 6, divisions: 12, y: -1.4 });
          scene.addAxes({ length: 2.8, labels: ['w1', 'Loss', 'w2'] });
          const loss = (x, z) => 0.24 * (x * x + z * z) - 0.55 * Math.cos(x * 1.1) * Math.cos(z * 1.1);
          scene.addSurface({ fn: loss, xRange: [-2.4, 2.4], zRange: [-2.4, 2.4], steps: 20, colorMode: 'height', wireframe: true });
          const ball = scene.addSphere({ radius: 0.16, color: '#ffc757', metalness: 0.55, roughness: 0.22, emissive: '#ffc757', emissiveIntensity: 0.35 });
          const grad = scene.addVector({ from: [0, 0, 0], to: [0, 0, 0], color: '#ff7e8a', label: '-grad' });
          const minLabel = scene.addLabel3D({ text: 'Global Min', pos: [0, loss(0, 0) + 0.35, 0], color: '#5ce0a8' });
          let rate = 1.0;
          scene.addSlider('Rate', 0.2, 2.5, 1.0, (v) => { rate = v; }, 0.1);
          scene.addToggle('Labels', true, (on) => { minLabel.setVisible(on); });
          scene.onUpdate((t) => {
            const p = (t * 0.22 * rate) % 1;
            const r = 2.1 * Math.pow(1 - p, 1.4);
            const a = p * 5.2;
            const x = r * Math.cos(a), z = r * Math.sin(a), y = loss(x, z) + 0.16;
            ball.setPosition(x, y, z);
            grad.setEndpoints([x, y, z], [x * 0.68, loss(x * 0.68, z * 0.68) + 0.16, z * 0.68]);
          });
        </script>
        """

    public static func systemPrompt(is3D: Bool) -> String {
        systemPrompt(is3D: is3D, responseLanguage: .english)
    }

    public static func systemPrompt(is3D: Bool, responseLanguage: SpokenLanguage) -> String {
        let base = is3D ? systemPrompt3D : systemPrompt
        switch responseLanguage {
        case .english:
            return base
        case .bengali:
            return base + "\n\n" + "language rule: write the [SAY] narration (and any short visible title/callout text meant for the user to read) in natural, clear spoken Bengali (বাংলা) using Bengali script ending sentences with dari (।), while keeping all HTML tags, CSS, JavaScript, and window.LC3D / window.LCInk API code in standard English/ASCII."
        }
    }
}

public struct ParsedVisualStage: Equatable, Sendable {
    public let narration: String
    public let htmlBody: String

    public init(narration: String, htmlBody: String) {
        self.narration = narration
        self.htmlBody = htmlBody
    }
}

public enum VisualStageParser {
    private static let stageMarkerRegex = try! NSRegularExpression(
        pattern: #"(?i)\[STAGE\]\s*:?"#,
        options: []
    )
    private static let sayMarkerRegex = try! NSRegularExpression(
        pattern: #"(?i)\[SAY\]\s*:?"#,
        options: []
    )
    private static let earlyHTMLAfterSayRegex = try! NSRegularExpression(
        pattern: #"(?is)\[SAY\]\s*:?([^\r\n]+)\r?\n\s*(?:<|```)"#,
        options: []
    )
    private static let fencedCodeRegex = try! NSRegularExpression(
        pattern: #"(?is)```(?:[a-z0-9_-]+)?\s*\r?\n?([\s\S]*?)```"#,
        options: []
    )
    private static let firstHTMLTagRegex = try! NSRegularExpression(
        pattern: #"(?i)<(?:style|svg|div|canvas)\b"#,
        options: []
    )

    /// Returns cleaned spoken narration once `[STAGE]` has begun (or HTML/code follows `[SAY]`)
    /// so TTS can start speaking while the HTML continues streaming.
    public static func extractEarlyNarration(from accumulated: String) -> String? {
        var cleaned = SpokenTextSanitizer.stripThinkingBlocks(accumulated)
        if let lastLT = cleaned.lastIndex(of: "<") {
            let tail = cleaned[lastLT...].lowercased()
            if "<think".hasPrefix(tail) || "<thought".hasPrefix(tail) {
                cleaned = String(cleaned[..<lastLT])
            }
        }
        let fullRange = NSRange(cleaned.startIndex..., in: cleaned)

        if let stageMatch = stageMarkerRegex.firstMatch(in: cleaned, range: fullRange),
           let stageRange = Range(stageMatch.range, in: cleaned) {
            let prefix = String(cleaned[..<stageRange.lowerBound])
            let narration = extractNarrationText(from: prefix)
            return narration.isEmpty ? nil : narration
        }

        if let earlyMatch = earlyHTMLAfterSayRegex.firstMatch(in: cleaned, range: fullRange),
           let sayRange = Range(earlyMatch.range(at: 1), in: cleaned) {
            let rawSay = String(cleaned[sayRange])
            let narration = SpokenTextSanitizer.sanitize(rawSay)
            return narration.isEmpty ? nil : narration
        }

        return nil
    }

    /// Parses a complete visual stage response into narration + sanitized-fence HTML fragment.
    /// Returns `nil` if the HTML body is empty or contains no `<` tags.
    public static func parse(_ raw: String) -> ParsedVisualStage? {
        let cleaned = SpokenTextSanitizer.stripThinkingBlocks(raw)
        let fullRange = NSRange(cleaned.startIndex..., in: cleaned)

        let beforeStage: String
        let rawStage: String

        if let stageMatch = stageMarkerRegex.firstMatch(in: cleaned, range: fullRange),
           let stageRange = Range(stageMatch.range, in: cleaned) {
            beforeStage = String(cleaned[..<stageRange.lowerBound])
            rawStage = String(cleaned[stageRange.upperBound...])
        } else if let fenceMatch = fencedCodeRegex.firstMatch(in: cleaned, range: fullRange),
                  let fullFenceRange = Range(fenceMatch.range, in: cleaned),
                  let innerRange = Range(fenceMatch.range(at: 1), in: cleaned) {
            beforeStage = String(cleaned[..<fullFenceRange.lowerBound])
            rawStage = String(cleaned[innerRange])
        } else if let tagMatch = firstHTMLTagRegex.firstMatch(in: cleaned, range: fullRange),
                  let tagRange = Range(tagMatch.range, in: cleaned) {
            beforeStage = String(cleaned[..<tagRange.lowerBound])
            rawStage = String(cleaned[tagRange.lowerBound...])
        } else {
            return nil
        }

        let htmlBody = stripCodeFences(rawStage).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !htmlBody.isEmpty, htmlBody.contains("<") else {
            return nil
        }

        let narration = extractNarrationText(from: beforeStage)
        return ParsedVisualStage(narration: narration, htmlBody: htmlBody)
    }

    private static func extractNarrationText(from prefix: String) -> String {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let range = NSRange(trimmed.startIndex..., in: trimmed)
        let candidate: String
        if let sayMatch = sayMarkerRegex.firstMatch(in: trimmed, range: range),
           let sayRange = Range(sayMatch.range, in: trimmed) {
            candidate = String(trimmed[sayRange.upperBound...])
        } else if trimmed.hasPrefix("<") || trimmed.hasPrefix("```") {
            return ""
        } else {
            candidate = trimmed
        }

        return SpokenTextSanitizer.sanitize(candidate)
    }

    private static func stripCodeFences(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullRange = NSRange(result.startIndex..., in: result)
        if let fenceMatch = fencedCodeRegex.firstMatch(in: result, range: fullRange),
           let innerRange = Range(fenceMatch.range(at: 1), in: result) {
            result = String(result[innerRange])
        }
        result = result.replacingOccurrences(
            of: #"(?im)^\s*```[a-z0-9_-]*\s*$"#,
            with: "",
            options: .regularExpression
        )
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct Streamed3DPrimitive: Equatable, Sendable {
    public let method: String
    public let configJSON: String

    public init(method: String, configJSON: String) {
        self.method = method
        self.configJSON = configJSON
    }
}

/// Pure, incremental extractor that scans streaming LLM 3D stage output for completed
/// `scene.add*( { ... } )` primitive calls and normalizes their JS object literals into
/// strict JSON suitable for live progressive rendering in `window.__lcLiveStream`.
public enum VisualStage3DStreamExtractor {
    public static let supportedMethods: Set<String> = [
        "addBox",
        "addCube",
        "addSphere",
        "addCylinder",
        "addCone",
        "addTorus",
        "addGear",
        "addCapsule",
        "addTube",
        "addPlane",
        "addGrid",
        "addAxes",
        "addVector",
        "addCurve3D",
        "addLabel3D",
    ]

    private static let droppedNonJSONKeys: Set<String> = [
        "parent",
        "fn",
        "onChange",
    ]

    private static let paletteColors: [String: String] = [
        "blue": "#58a6ff",
        "amber": "#ffc757",
        "green": "#5ce0a8",
        "coral": "#ff7e8a",
        "violet": "#c49bff",
        "steel": "#8b9bb4",
        "copper": "#e08b5a",
        "gold": "#f0c259",
        "white": "#e8edf5",
        "slate": "#9fb0c7",
        "bg": "#0d131e",
    ]

    private static let stageMarkerRegex = try! NSRegularExpression(
        pattern: #"(?i)\[STAGE\]\s*:?"#,
        options: []
    )
    private static let scriptTagRegex = try! NSRegularExpression(
        pattern: #"(?i)<script\b[^>]*>"#,
        options: []
    )

    public static func extractPrimitives(from accumulatedOutput: String) -> [Streamed3DPrimitive] {
        var cleaned = SpokenTextSanitizer.stripThinkingBlocks(accumulatedOutput)
        if let openThink = cleaned.range(of: "<think", options: .caseInsensitive) {
            cleaned = String(cleaned[..<openThink.lowerBound])
        }
        if let openThought = cleaned.range(of: "<thought", options: .caseInsensitive) {
            cleaned = String(cleaned[..<openThought.lowerBound])
        }
        guard !cleaned.isEmpty else { return [] }

        let fullRange = NSRange(cleaned.startIndex..., in: cleaned)
        let scanStart: String.Index
        if let stageMatch = stageMarkerRegex.firstMatch(in: cleaned, range: fullRange),
           let stageRange = Range(stageMatch.range, in: cleaned) {
            scanStart = stageRange.upperBound
        } else if let scriptMatch = scriptTagRegex.firstMatch(in: cleaned, range: fullRange),
                  let scriptRange = Range(scriptMatch.range, in: cleaned) {
            scanStart = scriptRange.upperBound
        } else {
            return []
        }

        let chars = Array(cleaned[scanStart...])
        var results: [Streamed3DPrimitive] = []
        var i = 0
        let n = chars.count

        while i < n {
            let ch = chars[i]

            // Skip line comments
            if ch == "/", i + 1 < n, chars[i + 1] == "/" {
                i += 2
                while i < n && chars[i] != "\n" && chars[i] != "\r" { i += 1 }
                continue
            }
            // Skip block comments
            if ch == "/", i + 1 < n, chars[i + 1] == "*" {
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i = min(n, i + 2)
                continue
            }
            // Skip quoted strings
            if ch == "\"" || ch == "'" || ch == "`" {
                i = skipQuotedString(chars, from: i)
                continue
            }

            if ch == "." {
                var j = i + 1
                j = skipWSAndComments(chars, from: j)
                let identStart = j
                while j < n && isIdentPart(chars[j]) { j += 1 }
                if j > identStart {
                    let methodName = String(chars[identStart..<j])
                    if supportedMethods.contains(methodName) {
                        var k = skipWSAndComments(chars, from: j)
                        if k < n && chars[k] == "(" {
                            k += 1
                            k = skipWSAndComments(chars, from: k)
                            if k < n && chars[k] == "{" {
                                if let objEnd = findMatchingBrace(chars, openIndex: k) {
                                    let afterObj = skipWSAndComments(chars, from: objEnd + 1)
                                    if afterObj < n && chars[afterObj] == ")" {
                                        let objectSlice = Array(chars[k...objEnd])
                                        if let json = normalizeJSObjectToJSON(objectSlice) {
                                            results.append(Streamed3DPrimitive(method: methodName, configJSON: json))
                                        }
                                        i = afterObj + 1
                                        continue
                                    }
                                }
                            }
                        }
                    }
                }
            }
            i += 1
        }

        return results
    }

    private static func isIdentStart(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95 || v == 36
    }

    private static func isIdentPart(_ ch: Character) -> Bool {
        if isIdentStart(ch) { return true }
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return v >= 48 && v <= 57
    }

    private static func skipQuotedString(_ chars: [Character], from start: Int) -> Int {
        let n = chars.count
        guard start < n else { return n }
        let quote = chars[start]
        var i = start + 1
        while i < n {
            if chars[i] == "\\" {
                i += 2
                continue
            }
            if chars[i] == quote {
                return i + 1
            }
            i += 1
        }
        return n
    }

    private static func skipWSAndComments(_ chars: [Character], from start: Int) -> Int {
        let n = chars.count
        var i = start
        while i < n {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
            } else if c == "/", i + 1 < n, chars[i + 1] == "/" {
                i += 2
                while i < n && chars[i] != "\n" && chars[i] != "\r" { i += 1 }
            } else if c == "/", i + 1 < n, chars[i + 1] == "*" {
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i = min(n, i + 2)
            } else {
                break
            }
        }
        return i
    }

    private static func findMatchingBrace(_ chars: [Character], openIndex: Int) -> Int? {
        let n = chars.count
        guard openIndex < n && chars[openIndex] == "{" else { return nil }
        var depth = 0
        var i = openIndex
        while i < n {
            let c = chars[i]
            if c == "/", i + 1 < n, chars[i + 1] == "/" {
                i += 2
                while i < n && chars[i] != "\n" && chars[i] != "\r" { i += 1 }
                continue
            }
            if c == "/", i + 1 < n, chars[i + 1] == "*" {
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i = min(n, i + 2)
                continue
            }
            if c == "\"" || c == "'" || c == "`" {
                let next = skipQuotedString(chars, from: i)
                if next >= n && (next == i + 1 || chars[n - 1] != c) {
                    return nil
                }
                i = next
                continue
            }
            if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    private static func normalizeJSObjectToJSON(_ chars: [Character]) -> String? {
        var parser = JSObjectLiteralParser(chars: chars)
        guard let object = parser.parseRootObject() else { return nil }
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              (try? JSONSerialization.jsonObject(with: data)) != nil,
              let jsonString = String(data: data, encoding: .utf8) else {
            return nil
        }
        return jsonString
    }

    private struct JSObjectLiteralParser {
        let chars: [Character]
        var idx: Int = 0

        var isAtEnd: Bool { idx >= chars.count }

        mutating func parseRootObject() -> [String: Any]? {
            skipWSAndComments()
            guard let dict = parseObject() else { return nil }
            skipWSAndComments()
            return isAtEnd ? dict : nil
        }

        mutating func skipWSAndComments() {
            idx = VisualStage3DStreamExtractor.skipWSAndComments(chars, from: idx)
        }

        mutating func parseObject() -> [String: Any]? {
            skipWSAndComments()
            guard !isAtEnd, chars[idx] == "{" else { return nil }
            idx += 1
            var result: [String: Any] = [:]

            while true {
                skipWSAndComments()
                guard !isAtEnd else { return nil }
                if chars[idx] == "}" {
                    idx += 1
                    return result
                }

                guard let key = parseKey() else { return nil }
                skipWSAndComments()
                guard !isAtEnd, chars[idx] == ":" else { return nil }
                idx += 1
                skipWSAndComments()

                if VisualStage3DStreamExtractor.droppedNonJSONKeys.contains(key) {
                    guard skipArbitraryValue() else { return nil }
                } else {
                    guard let value = parseValue() else { return nil }
                    result[key] = value
                }

                skipWSAndComments()
                guard !isAtEnd else { return nil }
                if chars[idx] == "," {
                    idx += 1
                    continue
                } else if chars[idx] == "}" {
                    idx += 1
                    return result
                } else {
                    return nil
                }
            }
        }

        mutating func parseKey() -> String? {
            skipWSAndComments()
            guard !isAtEnd else { return nil }
            let c = chars[idx]
            if c == "\"" || c == "'" {
                return parseString()
            }
            guard VisualStage3DStreamExtractor.isIdentStart(c) else { return nil }
            let start = idx
            while !isAtEnd && VisualStage3DStreamExtractor.isIdentPart(chars[idx]) {
                idx += 1
            }
            return String(chars[start..<idx])
        }

        mutating func parseArray() -> [Any]? {
            skipWSAndComments()
            guard !isAtEnd, chars[idx] == "[" else { return nil }
            idx += 1
            var items: [Any] = []

            while true {
                skipWSAndComments()
                guard !isAtEnd else { return nil }
                if chars[idx] == "]" {
                    idx += 1
                    return items
                }
                guard let val = parseValue() else { return nil }
                items.append(val)
                skipWSAndComments()
                guard !isAtEnd else { return nil }
                if chars[idx] == "," {
                    idx += 1
                    continue
                } else if chars[idx] == "]" {
                    idx += 1
                    return items
                } else {
                    return nil
                }
            }
        }

        mutating func parseValue() -> Any? {
            skipWSAndComments()
            guard !isAtEnd else { return nil }
            let c = chars[idx]

            if c == "\"" || c == "'" || c == "`" {
                return parseString()
            }
            if c == "[" {
                return parseArray()
            }
            if c == "{" {
                return parseObject()
            }
            if consumeKeyword("true") {
                return true
            }
            if consumeKeyword("false") {
                return false
            }
            if consumeKeyword("null") {
                return NSNull()
            }
            if let paletteHex = tryParsePaletteColor() {
                return paletteHex
            }
            if let number = parseMathExpression(), number.isFinite {
                return number
            }
            return nil
        }

        mutating func parseString() -> String? {
            guard !isAtEnd else { return nil }
            let quote = chars[idx]
            guard quote == "\"" || quote == "'" || quote == "`" else { return nil }
            idx += 1
            var out = ""
            while !isAtEnd {
                let c = chars[idx]
                if c == "\\" {
                    idx += 1
                    guard !isAtEnd else { return nil }
                    let esc = chars[idx]
                    idx += 1
                    switch esc {
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "\\": out.append("\\")
                    case "\"": out.append("\"")
                    case "'": out.append("'")
                    case "`": out.append("`")
                    default: out.append(esc)
                    }
                    continue
                }
                if quote == "`", c == "$", idx + 1 < chars.count, chars[idx + 1] == "{" {
                    // Dynamic template interpolation is not a static literal
                    return nil
                }
                if c == quote {
                    idx += 1
                    return out
                }
                out.append(c)
                idx += 1
            }
            return nil
        }

        mutating func tryParsePaletteColor() -> String? {
            let saved = idx
            let prefixes = [
                ["PALETTE"],
                ["LC3D", "palette"],
                ["window", "LC3D", "palette"],
            ]
            for prefix in prefixes {
                idx = saved
                var matched = true
                for segment in prefix {
                    guard consumeIdentifier(exact: segment) else {
                        matched = false
                        break
                    }
                    skipWSAndComments()
                    guard !isAtEnd, chars[idx] == "." else {
                        matched = false
                        break
                    }
                    idx += 1
                    skipWSAndComments()
                }
                if matched, let colorKey = readIdentifier()?.lowercased(),
                   let hex = VisualStage3DStreamExtractor.paletteColors[colorKey] {
                    return hex
                }
            }
            idx = saved
            return nil
        }

        mutating func consumeKeyword(_ word: String) -> Bool {
            let saved = idx
            guard let ident = readIdentifier(), ident == word else {
                idx = saved
                return false
            }
            return true
        }

        mutating func consumeIdentifier(exact word: String) -> Bool {
            let saved = idx
            guard let ident = readIdentifier(), ident == word else {
                idx = saved
                return false
            }
            return true
        }

        mutating func readIdentifier() -> String? {
            skipWSAndComments()
            guard !isAtEnd, VisualStage3DStreamExtractor.isIdentStart(chars[idx]) else { return nil }
            let start = idx
            while !isAtEnd && VisualStage3DStreamExtractor.isIdentPart(chars[idx]) {
                idx += 1
            }
            return String(chars[start..<idx])
        }

        mutating func parseMathExpression() -> Double? {
            guard var lhs = parseMultiplicative() else { return nil }
            while true {
                skipWSAndComments()
                guard !isAtEnd else { break }
                let op = chars[idx]
                if op == "+" || op == "-" {
                    idx += 1
                    guard let rhs = parseMultiplicative() else { return nil }
                    lhs = op == "+" ? (lhs + rhs) : (lhs - rhs)
                } else {
                    break
                }
            }
            return lhs.isFinite ? lhs : nil
        }

        mutating func parseMultiplicative() -> Double? {
            guard var lhs = parseUnary() else { return nil }
            while true {
                skipWSAndComments()
                guard !isAtEnd else { break }
                let op = chars[idx]
                if op == "*" || op == "/" {
                    idx += 1
                    guard let rhs = parseUnary() else { return nil }
                    if op == "/" {
                        guard abs(rhs) > 1e-12 else { return nil }
                        lhs /= rhs
                    } else {
                        lhs *= rhs
                    }
                } else {
                    break
                }
            }
            return lhs.isFinite ? lhs : nil
        }

        mutating func parseUnary() -> Double? {
            skipWSAndComments()
            guard !isAtEnd else { return nil }
            if chars[idx] == "+" {
                idx += 1
                return parseUnary()
            }
            if chars[idx] == "-" {
                idx += 1
                guard let v = parseUnary() else { return nil }
                return -v
            }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            skipWSAndComments()
            guard !isAtEnd else { return nil }
            let c = chars[idx]

            if c == "(" {
                idx += 1
                guard let inner = parseMathExpression() else { return nil }
                skipWSAndComments()
                guard !isAtEnd, chars[idx] == ")" else { return nil }
                idx += 1
                return inner
            }

            if c.isNumber || (c == "." && idx + 1 < chars.count && chars[idx + 1].isNumber) {
                return parseNumberLiteral()
            }

            let saved = idx
            if consumeIdentifier(exact: "Math") {
                skipWSAndComments()
                guard !isAtEnd, chars[idx] == "." else {
                    idx = saved
                    return nil
                }
                idx += 1
                guard let member = readIdentifier() else {
                    idx = saved
                    return nil
                }
                switch member {
                case "PI": return Double.pi
                case "E": return M_E
                case "SQRT2": return 2.0.squareRoot()
                case "LN2": return log(2.0)
                case "sin", "cos", "tan", "sqrt", "abs", "floor", "ceil", "round":
                    skipWSAndComments()
                    guard !isAtEnd, chars[idx] == "(" else { idx = saved; return nil }
                    idx += 1
                    guard let arg = parseMathExpression() else { idx = saved; return nil }
                    skipWSAndComments()
                    guard !isAtEnd, chars[idx] == ")" else { idx = saved; return nil }
                    idx += 1
                    switch member {
                    case "sin": return sin(arg)
                    case "cos": return cos(arg)
                    case "tan": return tan(arg)
                    case "sqrt": return arg >= 0 ? sqrt(arg) : nil
                    case "abs": return abs(arg)
                    case "floor": return floor(arg)
                    case "ceil": return ceil(arg)
                    case "round": return arg.rounded()
                    default: return nil
                    }
                case "pow", "min", "max":
                    skipWSAndComments()
                    guard !isAtEnd, chars[idx] == "(" else { idx = saved; return nil }
                    idx += 1
                    guard let a = parseMathExpression() else { idx = saved; return nil }
                    skipWSAndComments()
                    guard !isAtEnd, chars[idx] == "," else { idx = saved; return nil }
                    idx += 1
                    guard let b = parseMathExpression() else { idx = saved; return nil }
                    skipWSAndComments()
                    guard !isAtEnd, chars[idx] == ")" else { idx = saved; return nil }
                    idx += 1
                    switch member {
                    case "pow": return pow(a, b)
                    case "min": return min(a, b)
                    case "max": return max(a, b)
                    default: return nil
                    }
                default:
                    idx = saved
                    return nil
                }
            }

            idx = saved
            return nil
        }

        mutating func parseNumberLiteral() -> Double? {
            let start = idx
            var sawDigit = false
            while !isAtEnd && chars[idx].isNumber {
                sawDigit = true
                idx += 1
            }
            if !isAtEnd && chars[idx] == "." {
                idx += 1
                while !isAtEnd && chars[idx].isNumber {
                    sawDigit = true
                    idx += 1
                }
            }
            guard sawDigit else {
                idx = start
                return nil
            }
            if !isAtEnd && (chars[idx] == "e" || chars[idx] == "E") {
                let expStart = idx
                idx += 1
                if !isAtEnd && (chars[idx] == "+" || chars[idx] == "-") {
                    idx += 1
                }
                var sawExpDigit = false
                while !isAtEnd && chars[idx].isNumber {
                    sawExpDigit = true
                    idx += 1
                }
                if !sawExpDigit {
                    idx = expStart
                }
            }
            return Double(String(chars[start..<idx]))
        }

        mutating func skipArbitraryValue() -> Bool {
            var parenDepth = 0
            var bracketDepth = 0
            var braceDepth = 0
            var consumedAny = false

            while !isAtEnd {
                skipWSAndComments()
                guard !isAtEnd else { break }
                let c = chars[idx]
                if parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 && (c == "," || c == "}") {
                    return consumedAny
                }
                consumedAny = true
                if c == "\"" || c == "'" || c == "`" {
                    idx = VisualStage3DStreamExtractor.skipQuotedString(chars, from: idx)
                    continue
                }
                switch c {
                case "(": parenDepth += 1
                case ")":
                    guard parenDepth > 0 else { return false }
                    parenDepth -= 1
                case "[": bracketDepth += 1
                case "]":
                    guard bracketDepth > 0 else { return false }
                    bracketDepth -= 1
                case "{": braceDepth += 1
                case "}":
                    guard braceDepth > 0 else { return false }
                    braceDepth -= 1
                default:
                    break
                }
                idx += 1
            }
            return consumedAny && parenDepth == 0 && bracketDepth == 0 && braceDepth == 0
        }
    }
}

public enum VisualStageSandbox {
    public static let cspHeader = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:;"

    public static let blockAllNetworkRuleListJSON = """
        [
          {
            "trigger": {
              "url-filter": ".*"
            },
            "action": {
              "type": "block"
            }
          },
          {
            "trigger": {
              "url-filter": "^about:blank"
            },
            "action": {
              "type": "ignore-previous-rules"
            }
          }
        ]
        """

    private static let externalScriptTagRegex = try! NSRegularExpression(
        pattern: #"(?is)<script\b[^>]*\bsrc\s*=[^>]*>(?:[\s\S]*?</script>)?"#,
        options: []
    )
    private static let externalLinkTagRegex = try! NSRegularExpression(
        pattern: #"(?is)<link\b[^>]*\bhref\s*=\s*(?:"(?:https?:)?//[^"]*"|'(?:https?:)?//[^']*'|(?:https?:)?//[^\s>]+)[^>]*/?>"#,
        options: []
    )
    private static let iframeTagRegex = try! NSRegularExpression(
        pattern: #"(?is)<iframe\b[^>]*>(?:[\s\S]*?</iframe>)?"#,
        options: []
    )
    private static let objectTagRegex = try! NSRegularExpression(
        pattern: #"(?is)<object\b[^>]*>(?:[\s\S]*?</object>)?"#,
        options: []
    )
    private static let embedTagRegex = try! NSRegularExpression(
        pattern: #"(?is)<embed\b[^>]*>(?:[\s\S]*?</embed>)?"#,
        options: []
    )
    private static let metaRefreshTagRegex = try! NSRegularExpression(
        pattern: #"(?is)<meta\b[^>]*\bhttp-equiv\s*=\s*(?:"\s*refresh\s*"|'\s*refresh\s*'|refresh\b)[^>]*/?>"#,
        options: []
    )
    private static let cssImportRegex = try! NSRegularExpression(
        pattern: #"(?is)@import\b[^;]*;"#,
        options: []
    )
    private static let externalAttributeRegex = try! NSRegularExpression(
        pattern: #"(?is)(\b(?:src|href)\s*=\s*)(?:"(?:https?:)?//[^"]*"|'(?:https?:)?//[^']*')"#,
        options: []
    )
    private static let externalUnquotedAttributeRegex = try! NSRegularExpression(
        pattern: #"(?is)(\b(?:src|href)\s*=\s*)(?:https?:)?//[^\s>]+"#,
        options: []
    )
    private static let dangerousUriAttributeRegex = try! NSRegularExpression(
        pattern: #"(?is)(\b(?:src|href)\s*=\s*)(?:"\s*(?:javascript:|data\s*:\s*text/html)[^"]*"|'\s*(?:javascript:|data\s*:\s*text/html)[^']*')"#,
        options: []
    )
    private static let dangerousUriUnquotedAttributeRegex = try! NSRegularExpression(
        pattern: #"(?is)(\b(?:src|href)\s*=\s*)(?:javascript:|data\s*:\s*text/html)[^\s>]+"#,
        options: []
    )
    private static let externalCSSUrlRegex = try! NSRegularExpression(
        pattern: #"(?is)url\(\s*['"]?(?:https?:)?//[^)'"]*['"]?\s*\)"#,
        options: []
    )

    /// Removes external `<script src=...>`, `<link href="http...">`, `<iframe>`, `<object>`,
    /// `<embed>`, `<meta http-equiv="refresh">`, `@import`, external `http(s)://` / `//`, and
    /// `javascript:` / `data:text/html` `src=`/`href=` attributes while preserving inline
    /// `<svg>`, `<style>`, `<canvas>`, and inline `<script>`.
    public static func sanitizeExternalReferences(in html: String) -> String {
        var result = html
        result = replace(externalScriptTagRegex, in: result, with: "")
        result = replace(externalLinkTagRegex, in: result, with: "")
        result = replace(iframeTagRegex, in: result, with: "")
        result = replace(objectTagRegex, in: result, with: "")
        result = replace(embedTagRegex, in: result, with: "")
        result = replace(metaRefreshTagRegex, in: result, with: "")
        result = replace(cssImportRegex, in: result, with: "")
        result = replace(externalAttributeRegex, in: result, with: "$1\"\"")
        result = replace(externalUnquotedAttributeRegex, in: result, with: "$1\"\"")
        result = replace(dangerousUriAttributeRegex, in: result, with: "$1\"\"")
        result = replace(dangerousUriUnquotedAttributeRegex, in: result, with: "$1\"\"")
        result = replace(externalCSSUrlRegex, in: result, with: "none")
        return result
    }

    /// Wraps a sanitized HTML fragment in a self-contained dark-glass HTML5 document with
    /// strict CSP and the `window.__lcControl` bridge controlling CSS + Canvas2D + LC3D animations.
    public static func wrapOfflineDocument(
        body: String,
        reduceMotion: Bool = false,
        progressiveBuild3D: Bool = true
    ) -> String {
        let safeBody = sanitizeExternalReferences(in: body)
        let initialPaused = reduceMotion ? "true" : "false"
        let initialProgressive = progressiveBuild3D ? "true" : "false"

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="\(cspHeader)">
        <style>
          *, *::before, *::after { box-sizing: border-box; }
          html, body {
            margin: 0;
            padding: 0;
            width: 100%;
            height: 100%;
            overflow: hidden;
            background: #0d131e;
            color: #e8edf5;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
            display: flex;
            align-items: center;
            justify-content: center;
          }
          #lc-stage-root {
            width: 100%;
            height: 100%;
            display: flex;
            align-items: center;
            justify-content: center;
            position: relative;
            overflow: hidden;
          }
          #lc-stage-root > svg,
          #lc-stage-root > canvas {
            max-width: 100%;
            max-height: 100%;
            display: block;
          }
          .lc3d-btn {
            transition: border-color 140ms ease, background 140ms ease, color 140ms ease;
          }
          .lc3d-btn:hover {
            border-color: rgba(88, 166, 255, 0.78) !important;
          }
          .lc3d-slider input[type="range"] {
            margin: 0;
            height: 14px;
          }
        </style>
        <script>
        (function() {
          try {
            window.fetch = function() {
              return Promise.reject(new Error("offline"));
            };
          } catch (_) {}
          try {
            window.XMLHttpRequest = function() {
              throw new Error("offline");
            };
          } catch (_) {}
          try {
            window.WebSocket = function() {
              throw new Error("offline");
            };
          } catch (_) {}
          try {
            if (typeof navigator !== "undefined") {
              Object.defineProperty(navigator, "sendBeacon", {
                value: function() { return false; },
                configurable: true
              });
            }
          } catch (_) {
            try {
              if (typeof navigator !== "undefined") {
                navigator.sendBeacon = function() { return false; };
              }
            } catch (_) {}
          }

          var nativeRAF = window.requestAnimationFrame.bind(window);
          var nativeCAF = window.cancelAnimationFrame.bind(window);
          var paused = \(initialPaused);
          var speed = 1.0;
          var virtualTime = 0;
          var lastRealTime = performance.now();
          var nextId = 1;
          var queue = new Map();
          var scheduled = false;
          var nativeId = 0;

          function tick(realNow) {
            scheduled = false;
            nativeId = 0;
            var dt = Math.max(0, Math.min(realNow - lastRealTime, 100));
            lastRealTime = realNow;
            if (paused) {
              return;
            }
            virtualTime += dt * speed;
            var batch = Array.from(queue.entries());
            queue.clear();
            for (var i = 0; i < batch.length; i++) {
              try {
                batch[i][1](virtualTime);
              } catch (e) {
                console.error(e);
              }
            }
          }

          function schedule() {
            if (!scheduled && !paused && queue.size > 0) {
              scheduled = true;
              nativeId = nativeRAF(tick);
            }
          }

          window.requestAnimationFrame = function(cb) {
            var id = nextId++;
            queue.set(id, cb);
            schedule();
            return id;
          };

          window.cancelAnimationFrame = function(id) {
            queue.delete(id);
            if (queue.size === 0 && scheduled && nativeId) {
              nativeCAF(nativeId);
              scheduled = false;
              nativeId = 0;
            }
          };

          function syncCSSAnimations() {
            if (!document.getAnimations) return;
            var anims = document.getAnimations();
            for (var i = 0; i < anims.length; i++) {
              try {
                anims[i].playbackRate = speed;
                if (paused) anims[i].pause();
                else anims[i].play();
              } catch (_) {}
            }
          }

          var reduceMotion = \(initialPaused);
          window.__lcReduceMotion = \(initialPaused);
          window.__lc3DProgressiveBuild = \(initialProgressive);
          var inkAnimations = [];

          var inkState = 0x13579bdf;
          function inkSeed(n) {
            var v = Number(n);
            inkState = (isFinite(v) ? (v >>> 0) : 0x13579bdf) || 1;
          }
          function inkRand() {
            inkState = (inkState + 0x6D2B79F5) >>> 0;
            var t = Math.imul(inkState ^ (inkState >>> 15), 1 | inkState);
            t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
            return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
          }
          function inkSigned() {
            return inkRand() * 2 - 1;
          }
          function inkFmt(v) {
            return Math.round(v * 100) / 100;
          }
          function inkLinePass(x1, y1, x2, y2, roughness, bowing, passScale) {
            var dx = x2 - x1;
            var dy = y2 - y1;
            var len = Math.hypot(dx, dy);
            var r = (roughness == null ? 1.2 : Number(roughness)) * passScale;
            var b = bowing == null ? 1.0 : Number(bowing);
            var maxOff = Math.min(len * 0.12, 2.2 * r);
            var nx = len > 0.001 ? -dy / len : 0;
            var ny = len > 0.001 ? dx / len : 0;
            var bow = inkSigned() * b * Math.min(len * 0.04, 4.5) * r;
            var sx = x1 + inkSigned() * maxOff;
            var sy = y1 + inkSigned() * maxOff;
            var ex = x2 + inkSigned() * maxOff;
            var ey = y2 + inkSigned() * maxOff;
            var c1x = x1 + dx * 0.33 + nx * bow + inkSigned() * maxOff;
            var c1y = y1 + dy * 0.33 + ny * bow + inkSigned() * maxOff;
            var c2x = x1 + dx * 0.68 + nx * bow * 0.85 + inkSigned() * maxOff;
            var c2y = y1 + dy * 0.68 + ny * bow * 0.85 + inkSigned() * maxOff;
            return "M" + inkFmt(sx) + " " + inkFmt(sy) +
              " C" + inkFmt(c1x) + " " + inkFmt(c1y) +
              " " + inkFmt(c2x) + " " + inkFmt(c2y) +
              " " + inkFmt(ex) + " " + inkFmt(ey);
          }
          function inkLoopPass(cx, cy, r, roughness, startOffset, sweep, passScale) {
            var steps = 12;
            var rough = (roughness == null ? 1.2 : Number(roughness)) * passScale;
            var wobble = Math.min(r * 0.09, 2.6 * rough);
            var rx = r + inkSigned() * wobble * 0.6;
            var ry = r + inkSigned() * wobble * 0.6;
            var pts = [];
            for (var i = 0; i <= steps; i++) {
              var a = startOffset + sweep * (i / steps);
              var dr = inkSigned() * wobble;
              pts.push([
                cx + (rx + dr) * Math.cos(a),
                cy + (ry + dr) * Math.sin(a)
              ]);
            }
            var d = "M" + inkFmt(pts[0][0]) + " " + inkFmt(pts[0][1]);
            for (var j = 1; j < pts.length - 1; j++) {
              var mx = (pts[j][0] + pts[j + 1][0]) * 0.5;
              var my = (pts[j][1] + pts[j + 1][1]) * 0.5;
              d += " Q" + inkFmt(pts[j][0]) + " " + inkFmt(pts[j][1]) + " " + inkFmt(mx) + " " + inkFmt(my);
            }
            var last = pts[pts.length - 1];
            d += " L" + inkFmt(last[0]) + " " + inkFmt(last[1]);
            return d;
          }

          window.LCInk = {
            seed: function(n) {
              inkSeed(n);
            },
            line: function(x1, y1, x2, y2, opts) {
              var o = opts || {};
              return inkLinePass(x1, y1, x2, y2, o.roughness, o.bowing, 1.0) + " " +
                inkLinePass(x1, y1, x2, y2, o.roughness, o.bowing, 1.35);
            },
            rect: function(x, y, w, h, opts) {
              var o = opts || {};
              return window.LCInk.line(x, y, x + w, y, o) + " " +
                window.LCInk.line(x + w, y, x + w, y + h, o) + " " +
                window.LCInk.line(x + w, y + h, x, y + h, o) + " " +
                window.LCInk.line(x, y + h, x, y, o);
            },
            circle: function(cx, cy, r, opts) {
              var o = opts || {};
              var radius = Math.max(1, Number(r) || 1);
              var baseAngle = inkRand() * Math.PI * 2;
              return inkLoopPass(cx, cy, radius, o.roughness, baseAngle, Math.PI * 2.12, 1.0) + " " +
                inkLoopPass(cx, cy, radius, o.roughness, baseAngle + 0.2, Math.PI * 2.06, 1.3);
            },
            arrow: function(x1, y1, x2, y2, opts) {
              var o = opts || {};
              var shaft = window.LCInk.line(x1, y1, x2, y2, o);
              var len = Math.hypot(x2 - x1, y2 - y1);
              if (len < 0.001) return shaft;
              var head = o.headSize != null ? Number(o.headSize) : Math.min(22, Math.max(9, len * 0.22));
              var back = Math.atan2(y1 - y2, x1 - x2);
              var spread = 0.48;
              var bx1 = x2 + Math.cos(back + spread) * head;
              var by1 = y2 + Math.sin(back + spread) * head;
              var bx2 = x2 + Math.cos(back - spread) * head;
              var by2 = y2 + Math.sin(back - spread) * head;
              return shaft + " " +
                inkLinePass(bx1, by1, x2, y2, o.roughness, o.bowing, 0.9) + " " +
                inkLinePass(x2, y2, bx2, by2, o.roughness, o.bowing, 0.9);
            },
            animateStroke: function(svgPathEl, durationMs, delayMs) {
              if (!svgPathEl || typeof svgPathEl.getTotalLength !== "function") return;
              var len = svgPathEl.getTotalLength();
              if (!isFinite(len) || len <= 0) return;
              var dur = Math.max(1, Number(durationMs) || 600);
              var delay = Math.max(0, Number(delayMs) || 0);
              svgPathEl.style.strokeDasharray = String(len);
              if (reduceMotion) {
                svgPathEl.style.strokeDashoffset = "0";
                return;
              }
              svgPathEl.style.strokeDashoffset = String(len);
              var anim = {
                el: svgPathEl,
                len: len,
                dur: dur,
                delay: delay,
                start: virtualTime + delay,
                active: true
              };
              anim.step = function(now) {
                if (!anim.active) return;
                var elapsed = now - anim.start;
                if (elapsed <= 0) {
                  anim.el.style.strokeDashoffset = String(anim.len);
                  window.requestAnimationFrame(anim.step);
                  return;
                }
                var u = Math.min(1, elapsed / anim.dur);
                var eased = u < 0.5 ? 4 * u * u * u : 1 - Math.pow(-2 * u + 2, 3) / 2;
                anim.el.style.strokeDashoffset = String(anim.len * (1 - eased));
                if (u < 1) {
                  window.requestAnimationFrame(anim.step);
                } else {
                  anim.active = false;
                }
              };
              inkAnimations.push(anim);
              window.requestAnimationFrame(anim.step);
            }
          };

          var resetCameraHooks = [];
          var replayHooks = [];

          window.__lcControl = {
            setPaused: function(p) {
              paused = !!p;
              lastRealTime = performance.now();
              syncCSSAnimations();
              if (!paused) schedule();
            },
            setSpeed: function(r) {
              var val = Number(r);
              if (!isFinite(val) || val <= 0) val = 1.0;
              speed = val;
              syncCSSAnimations();
            },
            resetCamera: function() {
              for (var i = 0; i < resetCameraHooks.length; i++) {
                try { resetCameraHooks[i](); } catch (e) { console.error(e); }
              }
            },
            _registerResetCamera: function(fn) {
              if (typeof fn === "function") resetCameraHooks.push(fn);
            },
            _registerReplay: function(fn) {
              if (typeof fn === "function") replayHooks.push(fn);
            },
            replay: function() {
              virtualTime = 0;
              lastRealTime = performance.now();
              window.__lc3DProgressiveBuild = true;
              for (var k = 0; k < inkAnimations.length; k++) {
                var a = inkAnimations[k];
                a.start = a.delay;
                a.el.style.strokeDashoffset = String(a.len);
                if (!a.active) {
                  a.active = true;
                  window.requestAnimationFrame(a.step);
                }
              }
              for (var r = 0; r < replayHooks.length; r++) {
                try { replayHooks[r](); } catch (e) { console.error(e); }
              }
              if (document.getAnimations) {
                var anims = document.getAnimations();
                for (var i = 0; i < anims.length; i++) {
                  try {
                    anims[i].currentTime = 0;
                    anims[i].playbackRate = speed;
                    if (paused) anims[i].pause();
                    else anims[i].play();
                  } catch (_) {}
                }
              }
              if (!paused) schedule();
            }
          };

        \(VisualStage3DEngine.bootstrapScript)

          if (paused) {
            document.addEventListener("DOMContentLoaded", syncCSSAnimations);
            window.addEventListener("load", syncCSSAnimations);
          }
        })();
        </script>
        </head>
        <body>
        <div id="lc-stage-root">
        \(safeBody)
        </div>
        </body>
        </html>
        """
    }

    /// Builds a 100% offline, CSP-locked HTML document for live streaming 3D construction.
    /// Mounts an interactive orbiting blueprint grid immediately and exposes
    /// `window.__lcLiveStream = { appendPrimitive(method, cfgObj), setPartCount(n) }`
    /// so completed 3D primitives sketch in progressively as tokens arrive.
    public static func live3DStreamingHTML(title: String, reduceMotion: Bool = false) -> String {
        let escapedTitle = escapeHTML(title)
        let body = """
        <style>
          #lc-live-badge {
            position: absolute;
            left: 12px;
            bottom: 12px;
            z-index: 6;
            display: inline-flex;
            align-items: center;
            gap: 7px;
            padding: 5px 11px;
            border-radius: 999px;
            border: 1px solid rgba(88, 166, 255, 0.44);
            background: rgba(13, 19, 30, 0.88);
            color: #d6e6ff;
            font-size: 11.5px;
            font-weight: 600;
            font-variant-numeric: tabular-nums;
            pointer-events: none;
            backdrop-filter: blur(8px);
            box-shadow: 0 4px 14px rgba(0, 0, 0, 0.36);
          }
          #lc-live-dot {
            width: 7px;
            height: 7px;
            border-radius: 50%;
            background: #58a6ff;
            box-shadow: 0 0 8px rgba(88, 166, 255, 0.85);
            animation: lcLivePulse 1.3s ease-in-out infinite;
          }
          @keyframes lcLivePulse {
            0%, 100% { opacity: 0.45; transform: scale(0.88); }
            50% { opacity: 1.0; transform: scale(1.18); }
          }
        </style>
        <canvas id="stage3d" aria-label="\(escapedTitle)" style="width:100%;height:100%;display:block"></canvas>
        <div id="lc-live-badge"><span id="lc-live-dot"></span><span id="lc-live-text">Sketching 3D live…</span></div>
        <script>
        (function() {
          window.__lcLiveStreamActive = true;
          var reduce = window.__lcReduceMotion === true;
          var scene = window.LC3D.createScene("stage3d", {
            yaw: 0.68,
            pitch: 0.42,
            distance: 7.6,
            fov: 46,
            autoRotate: 0.34,
            dragOrbit: true,
            zoom: true,
            style: "shaded",
            progressiveBuild: !reduce
          });
          var defaultGrid = scene.addGrid({
            size: 7,
            divisions: 14,
            y: -1.4,
            color: "rgba(88,166,255,0.16)",
            accentColor: "rgba(88,166,255,0.34)"
          });
          var partCount = 0;
          var textEl = document.getElementById("lc-live-text");

          function renderBadge() {
            if (!textEl) return;
            if (partCount <= 0) {
              textEl.textContent = "Sketching 3D live\\u2026";
            } else {
              textEl.textContent = "Sketching 3D live \\u00B7 " + partCount + (partCount === 1 ? " part" : " parts");
            }
          }

          window.__lcLiveStream = {
            appendPrimitive: function(method, cfgObj) {
              if (!method || typeof scene[method] !== "function") return false;
              var cfg = cfgObj;
              if (typeof cfg === "string") {
                try { cfg = JSON.parse(cfg); } catch (_) { return false; }
              }
              if (!cfg || typeof cfg !== "object") cfg = {};
              if (method === "addGrid" && defaultGrid) {
                try { defaultGrid.remove(); } catch (_) {}
                defaultGrid = null;
              }
              try {
                scene[method](cfg);
                partCount += 1;
                renderBadge();
                if (reduce) {
                  scene.renderFrame();
                }
                return true;
              } catch (e) {
                if (typeof console !== "undefined" && console.error) console.error(e);
                return false;
              }
            },
            setPartCount: function(n) {
              var val = Math.max(0, Math.round(Number(n) || 0));
              partCount = val;
              renderBadge();
            },
            getPartCount: function() {
              return partCount;
            }
          };
        })();
        </script>
        """
        return wrapOfflineDocument(body: body, reduceMotion: reduceMotion, progressiveBuild3D: true)
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
