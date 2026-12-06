#!/usr/bin/env node
// Portable, zero-token Understand-Anything knowledge-graph generator for LocalClicky.
// Scans Swift, C, Header, Shell, MJS, and top-level config/docs/plist/entitlements.
// Outputs `.understand-anything/knowledge-graph.json` (<100ms).
import fs from "node:fs";
import path from "node:path";
import { execFileSync } from "node:child_process";

const startMs = performance.now();
const root = path.resolve(process.cwd());
const outDir = path.join(root, ".understand-anything");
const outPath = path.join(outDir, "knowledge-graph.json");

const SCAN_DIRS = ["Sources", "Tests", "scripts"];
const TOP_FILES = [
	"Package.swift",
	"AGENTS.md",
	"README.md",
	"docs/ARCHITECTURE.md",
	"Sources/LocalClicky/Resources/Info.plist",
	"Sources/LocalClicky/Resources/LocalClicky.entitlements",
];
const CODE_EXTS = new Set([".swift", ".c", ".h", ".sh", ".mjs"]);
const IGNORE_DIRS = new Set([".git", ".build", "node_modules", "dist", "build", "vendor", ".understand-anything"]);

function walk(dir, acc = []) {
	if (!fs.existsSync(dir)) return acc;
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		if (IGNORE_DIRS.has(entry.name) || entry.name.startsWith(".")) continue;
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) walk(full, acc);
		else if (CODE_EXTS.has(path.extname(entry.name))) acc.push(full);
	}
	return acc;
}

const rel = (absPath) => path.relative(root, absPath).split(path.sep).join("/");

function getGitHead() {
	try {
		return execFileSync("git", ["rev-parse", "--short", "HEAD"], { cwd: root, encoding: "utf8" }).trim();
	} catch {
		return "unknown";
	}
}

function extractLeadingComment(text) {
	const comments = [];
	for (const raw of text.split("\n").slice(0, 14)) {
		const line = raw.trim();
		if (line === "---" || line === "" || line.startsWith("#!") || line.startsWith("/**") || line === "*/") continue;
		if (line.startsWith("///")) comments.push(line.replace(/^\/\/\/\s?/, ""));
		else if (line.startsWith("//")) comments.push(line.replace(/^\/\/\s?/, ""));
		else if (line.startsWith("#") && !line.startsWith("#[") && !line.startsWith("#include")) comments.push(line.replace(/^#\s?/, ""));
		else if (line.startsWith("*")) comments.push(line.replace(/^\*\s?/, ""));
		else break;
	}
	return comments.join(" ").trim().slice(0, 240);
}

function stripLineComments(text) {
	return text.replace(/\/\/[^\n]*/g, "");
}

function extractSwiftTypes(text) {
	const types = new Set();
	const typeRe = /^\s*(?:@[A-Za-z0-9_]+(?:\([^)]*\))?\s+)*(?:public\s+|internal\s+)?(?:final\s+)?(?:actor|class|struct|enum|protocol)\s+([A-Z][A-Za-z0-9_]*)/;
	for (const line of text.split("\n")) {
		const trimmed = line.trimStart();
		if (trimmed.startsWith("//") || trimmed.startsWith("/*") || trimmed.startsWith("*")) continue;
		if (/^(?:private|fileprivate)\b/.test(trimmed)) continue;
		const m = line.match(typeRe);
		if (m && m[1] !== "CodingKeys") types.add(m[1]);
	}
	return [...types];
}

function extractExports(text, ext) {
	const out = new Set();
	if (ext === ".swift") {
		for (const t of extractSwiftTypes(text)) out.add(t);
		const topFuncRe = /^(?:@[A-Za-z0-9_]+(?:\([^)]*\))?\s+)*(?:public\s+|internal\s+)?func\s+([A-Za-z_][A-Za-z0-9_]*)/gm;
		for (const m of text.matchAll(topFuncRe)) out.add(m[1]);
	} else if (ext === ".mjs" || ext === ".js") {
		for (const m of text.matchAll(/export\s+(?:async\s+)?(?:function|const|let|class|type|interface)\s+([A-Za-z0-9_]+)/g)) out.add(m[1]);
	} else if (ext === ".sh") {
		for (const m of text.matchAll(/^([a-zA-Z_][a-zA-Z0-9_]*)\s*\(\)\s*\{/gm)) out.add(m[1]);
	}
	return [...out].slice(0, 16);
}

function extractRelativeImports(text) {
	const specs = new Set();
	for (const m of text.matchAll(/(?:import|export)\s+(?:[\s\S]*?\s+from\s+)?["'](\.[^"']+)["']/g)) specs.add(m[1]);
	for (const m of text.matchAll(/require\(\s*["'](\.[^"']+)["']\s*\)/g)) specs.add(m[1]);
	return [...specs];
}

function resolveImport(fromAbs, spec) {
	const base = path.resolve(path.dirname(fromAbs), spec);
	for (const c of [base, `${base}.mjs`, `${base}.js`, path.join(base, "index.mjs"), path.join(base, "index.js")]) {
		if (fs.existsSync(c) && fs.statSync(c).isFile()) return rel(c);
	}
	return null;
}

const ROUTING_INFERENCE_RE = /^(ConversationRouter|InferenceProvider|OllamaClient|PiHarnessClient|OpenAICompatClient|LocalModels|LocalPrompts|HardwareAdvisor|AutotuneBridge|WebReachTool|SpokenTextSegmenter|BrowserCommandPlanner|AppCommandPlanner|ComputerActionPlanner|CustomSites|TurnTimer|GatewayErrorSpeech)/;
const VISION_OVERLAYS_UI_RE = /^(Pointing|PointSnap|PointThenDraw|Ink|Sketch|ShapeTag|MarkGeometry|DrawingRouting|ScreenMapping|GestureSummary|SpeechMarkScheduler|PressCapture|Streaming)/;
const AGENTS_ACTIONS_SAFETY_RE = /^(Agent|ActionAdapter|RiskGate|SendGuard|Drive|Media|Draft|EmailDraft|BearNote|ComposeTarget|SpelledAddress|StrictURLEncoder|ConsentAnswer|InputInterlock|WebContentAccess|WebPageReading|AttemptGate|ClickGate|LabelMap|PageProbe|YouTubeSearchResults|Accessibility)/;

function classifyLayer(id) {
	if (/^(Package\.swift|AGENTS\.md|README\.md|docs\/|Sources\/LocalClicky\/Resources\/)/.test(id)) return "config-docs";
	if (/^(Tests\/|Sources\/localbrain-harness\/|scripts\/)/.test(id)) return "tests-harness-scripts";
	if (/^(Sources\/LocalClicky\/(App|Voice|Local|System)\/|Sources\/CSherpaOnnx\/)/.test(id)) return "app-shell-voice";
	if (/^(Sources\/LocalClickyActions\/|Sources\/LocalClicky\/(Agent|Actions|Browser)\/)/.test(id)) return "agents-actions-safety";
	if (/^Sources\/LocalClicky\/(Overlay|Capture|Panel|Design)\//.test(id)) return "vision-overlays-ui";

	const base = path.basename(id, path.extname(id));
	if (AGENTS_ACTIONS_SAFETY_RE.test(base)) return "agents-actions-safety";
	if (VISION_OVERLAYS_UI_RE.test(base)) return "vision-overlays-ui";
	if (ROUTING_INFERENCE_RE.test(base)) return "routing-inference";
	return "routing-inference";
}

const LAYER_ORDER = [
	"config-docs",
	"app-shell-voice",
	"routing-inference",
	"vision-overlays-ui",
	"agents-actions-safety",
	"tests-harness-scripts",
];

const files = [
	...TOP_FILES.map((f) => path.join(root, f)).filter((f) => fs.existsSync(f)),
	...SCAN_DIRS.flatMap((d) => walk(path.join(root, d))),
];
const seen = new Set();
const uniqueFiles = files.filter((f) => {
	const r = rel(f);
	if (seen.has(r)) return false;
	seen.add(r);
	return true;
});

const fileCache = new Map();
const nodes = [];
const edges = [];
const edgeKeys = new Set();
const layerMap = new Map(LAYER_ORDER.map((id) => [id, []]));
const langs = new Set();

// Map uniquely exported Swift types from non-test Sources/ to their defining file.
const symbolCandidates = new Map();

for (const absPath of uniqueFiles) {
	const id = rel(absPath);
	const text = fs.readFileSync(absPath, "utf8");
	fileCache.set(id, { absPath, text });
	const lines = text.split("\n").length;
	const ext = path.extname(id);
	if (ext) langs.add(ext.slice(1));
	const exportsList = CODE_EXTS.has(ext) ? extractExports(text, ext) : [];
	const comment = CODE_EXTS.has(ext) ? extractLeadingComment(text) : "";
	const layer = classifyLayer(id);
	if (!layerMap.has(layer)) layerMap.set(layer, []);
	layerMap.get(layer).push(id);

	if (ext === ".swift" && id.startsWith("Sources/")) {
		for (const sym of extractSwiftTypes(text)) {
			if (sym.length < 4) continue;
			if (!symbolCandidates.has(sym)) symbolCandidates.set(sym, new Set());
			symbolCandidates.get(sym).add(id);
		}
	}

	nodes.push({
		id,
		type: CODE_EXTS.has(ext) && id !== "Package.swift" ? "file" : "config",
		name: path.basename(id),
		filePath: id,
		layer,
		lines,
		exports: exportsList,
		summary: comment || (exportsList.length ? `Exports: ${exportsList.join(", ")}` : `${id} (${lines} lines)`),
		tags: [layer, ext.replace(".", "") || "file"],
		complexity: lines > 250 ? "high" : lines > 80 ? "medium" : "low",
	});
}

function addEdge(source, target, type, description) {
	if (!seen.has(source) || !seen.has(target) || source === target) return;
	const key = `${source}->${target}`;
	if (edgeKeys.has(key)) return;
	edgeKeys.add(key);
	edges.push({ source, target, type, description });
}

// Explicit runtime/architectural edges static syntax misses
const semanticEdges = [
	// Package targets
	["Package.swift", "Sources/LocalClicky/App/LocalClickyApp.swift", "defines LocalClicky executable target"],
	["Package.swift", "Sources/LocalBrainKit/ConversationRouter.swift", "defines LocalBrainKit library target"],
	["Package.swift", "Sources/LocalClickyActions/AccessibilityActions.swift", "defines LocalClickyActions target"],
	["Package.swift", "Sources/CSherpaOnnx/shim.c", "defines CSherpaOnnx C target"],
	["Package.swift", "Sources/localbrain-harness/main.swift", "defines localbrain-harness CLI target"],
	// App entrypoint & coordinator
	["Sources/LocalClicky/App/LocalClickyApp.swift", "Sources/LocalClicky/App/CompanionManager.swift", "hosts CompanionManager in menu-bar app delegate"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalBrainKit/ConversationRouter.swift", "routes each voice turn via ConversationRouter"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalBrainKit/InferenceProvider.swift", "dispatches LLM inference via InferenceProvider"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalClicky/Local/PiProcessTransport.swift", "manages warm Pi JSON-RPC worker lifecycle"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalClicky/App/VoiceSessionController.swift", "coordinates push-to-talk and drive shortcut states"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalClicky/App/OverlaySceneCoordinator.swift", "drives cursor, ink, and kept-sketch overlays"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalClicky/Agent/DriveAgentRun.swift", "launches drive-mode agent runs"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalClicky/Agent/MediaAgentRun.swift", "launches YouTube media agent runs"],
	["Sources/LocalClicky/App/CompanionManager.swift", "Sources/LocalClicky/Agent/DraftAgentRun.swift", "launches email/note draft agent runs"],
	// Inference backends
	["Sources/LocalBrainKit/InferenceProvider.swift", "Sources/LocalBrainKit/OllamaClient.swift", "implements local Ollama HTTP backend"],
	["Sources/LocalBrainKit/InferenceProvider.swift", "Sources/LocalBrainKit/PiHarnessClient.swift", "implements T3 Pi / Maple JSON-RPC backend"],
	["Sources/LocalBrainKit/InferenceProvider.swift", "Sources/LocalBrainKit/OpenAICompatClient.swift", "implements Studio Broker loopback OpenAI backend"],
	// Panel & model creator
	["Sources/LocalClicky/Panel/CompanionPanelView.swift", "Sources/LocalClicky/Panel/ModelCreatorSheet.swift", "presents ModelCreatorSheet for Ollama/profile creation"],
	["Sources/LocalClicky/Panel/CompanionPanelView.swift", "Sources/LocalClicky/App/CompanionManager.swift", "observes and controls CompanionManager state"],
	// Drive agent runtime
	["Sources/LocalClicky/Agent/DriveAgentRun.swift", "Sources/LocalBrainKit/AgentLoop.swift", "executes model-driven step loop"],
	["Sources/LocalClicky/Agent/DriveAgentRun.swift", "Sources/LocalBrainKit/RiskGate.swift", "gates actions for consent or refusal"],
	["Sources/LocalClicky/Agent/DriveAgentRun.swift", "Sources/LocalClickyActions/AccessibilityActions.swift", "reads AX tree and executes background AXPress"],
	["Sources/LocalClicky/Agent/DriveAgentRun.swift", "Sources/LocalClicky/Actions/DriveInputExecutor.swift", "posts tagged foreground keyboard/scroll events"],
	["Sources/LocalClicky/Agent/DriveAgentRun.swift", "Sources/LocalClicky/Agent/DriveRunPanel.swift", "renders step status and consent UI"],
	// Neural TTS C-ABI bridge
	["Sources/LocalClicky/Local/PiperSpeechSynthesisClient.swift", "Sources/CSherpaOnnx/shim.c", "calls sherpa-onnx neural TTS via CSherpaOnnx"],
	// App bundle build script
	["scripts/build-app.sh", "Package.swift", "builds SwiftPM release binary"],
	["scripts/build-app.sh", "Sources/LocalClicky/Resources/Info.plist", "embeds bundle metadata into LocalClicky.app"],
	["scripts/build-app.sh", "Sources/LocalClicky/Resources/LocalClicky.entitlements", "codesigns LocalClicky.app with entitlements"],
];

for (const [source, target, description] of semanticEdges) {
	addEdge(source, target, "semantic", description);
}

// Unique Swift symbol -> defining file map
const symbolToFile = new Map();
for (const [sym, defs] of symbolCandidates.entries()) {
	if (defs.size === 1) symbolToFile.set(sym, [...defs][0]);
}

const MAX_AUTO_DEPS_PER_FILE = 10;

for (const [id, { absPath, text }] of fileCache.entries()) {
	const ext = path.extname(id);
	if (ext === ".mjs" || ext === ".js") {
		for (const spec of extractRelativeImports(text)) {
			const target = resolveImport(absPath, spec);
			if (target) addEdge(id, target, "dependency", `imports ${spec}`);
		}
		continue;
	}
	if (ext !== ".swift") continue;

	const cleanText = stripLineComments(text);
	const refsByTarget = new Map();
	for (const m of cleanText.matchAll(/\b([A-Z][A-Za-z0-9_]*)\b/g)) {
		const target = symbolToFile.get(m[1]);
		if (!target || target === id) continue;
		if (!refsByTarget.has(target)) refsByTarget.set(target, new Set());
		refsByTarget.get(target).add(m[1]);
	}

	const rankedTargets = [...refsByTarget.entries()]
		.sort((a, b) => b[1].size - a[1].size || a[0].localeCompare(b[0]))
		.slice(0, MAX_AUTO_DEPS_PER_FILE);

	for (const [target, syms] of rankedTargets) {
		const preview = [...syms].slice(0, 3).join(", ");
		addEdge(id, target, "dependency", `references ${preview}`);
	}
}

const layers = [...layerMap.entries()]
	.filter(([, memberNodes]) => memberNodes.length > 0)
	.map(([id, memberNodes]) => ({
		id,
		name: id.replace(/-/g, " "),
		nodes: memberNodes,
	}));

const tourSpecs = [
	{
		step: 1,
		title: "App Shell, Push-to-Talk & Voice Pipeline",
		nodes: [
			"Package.swift",
			"Sources/LocalClicky/App/LocalClickyApp.swift",
			"Sources/LocalClicky/App/CompanionManager.swift",
			"Sources/LocalClicky/App/VoiceSessionController.swift",
			"Sources/LocalClicky/Voice/GlobalPushToTalkShortcutMonitor.swift",
			"Sources/LocalClicky/Local/PiperSpeechSynthesisClient.swift",
			"Sources/CSherpaOnnx/shim.c",
		],
		summary: "SwiftPM entrypoints, menu-bar lifecycle, Control+Option push-to-talk dictation, and in-process Piper neural TTS via CSherpaOnnx.",
	},
	{
		step: 2,
		title: "Turn Routing & Local Inference Backends",
		nodes: [
			"Sources/LocalBrainKit/ConversationRouter.swift",
			"Sources/LocalBrainKit/InferenceProvider.swift",
			"Sources/LocalBrainKit/OllamaClient.swift",
			"Sources/LocalBrainKit/PiHarnessClient.swift",
			"Sources/LocalBrainKit/OpenAICompatClient.swift",
			"Sources/LocalClicky/Local/PiProcessTransport.swift",
			"Sources/LocalBrainKit/HardwareAdvisor.swift",
		],
		summary: "Deterministic per-turn routing across screen/text/actions and the four local inference backends (Ollama, T3 Pi, T3 Maple, Studio Broker).",
	},
	{
		step: 3,
		title: "Vision, Pointing, Ink & Sketch Overlays",
		nodes: [
			"Sources/LocalClicky/App/OverlaySceneCoordinator.swift",
			"Sources/LocalClicky/Overlay/OverlayWindow.swift",
			"Sources/LocalClicky/Capture/InkTurnPreparer.swift",
			"Sources/LocalBrainKit/PointingTag.swift",
			"Sources/LocalBrainKit/Sketch.swift",
			"Sources/LocalClicky/Panel/CompanionPanelView.swift",
			"Sources/LocalClicky/Panel/ModelCreatorSheet.swift",
		],
		summary: "Screen capture, live ink compositing, [POINT] grounding cursor animation, step sketches, and the menu-bar panel/model creator UI.",
	},
	{
		step: 4,
		title: "Computer Use, Drive Mode & Safety Gates",
		nodes: [
			"Sources/LocalBrainKit/AgentLoop.swift",
			"Sources/LocalBrainKit/RiskGate.swift",
			"Sources/LocalBrainKit/SendGuard.swift",
			"Sources/LocalClickyActions/AccessibilityActions.swift",
			"Sources/LocalClicky/Agent/DriveAgentRun.swift",
			"Sources/LocalClicky/Agent/MediaAgentRun.swift",
			"Sources/LocalClicky/Agent/DraftAgentRun.swift",
		],
		summary: "Model-driven Drive mode, fixed YouTube media and Gmail/Bear draft agents, RiskGate/SendGuard safety checks, and background AXPress execution.",
	},
	{
		step: 5,
		title: "Unit Tests, Headless Harness & App Packaging",
		nodes: [
			"Sources/localbrain-harness/main.swift",
			"Tests/LocalBrainKitTests/VoiceRoutingRegressionTests.swift",
			"Tests/LocalBrainKitTests/AgentLoopTests.swift",
			"Tests/LocalBrainKitTests/InkTurnPolicyTests.swift",
			"scripts/build-app.sh",
			"Sources/LocalClicky/Resources/Info.plist",
			"Sources/LocalClicky/Resources/LocalClicky.entitlements",
		],
		summary: "Headless verification CLI, LocalBrainKit XCTest suite, and LocalClicky.app bundle build/signing pipeline.",
	},
];

const tour = tourSpecs.map((stop) => {
	const missing = stop.nodes.filter((id) => !seen.has(id));
	if (missing.length > 0) {
		throw new Error(`Tour step ${stop.step} references missing nodes: ${missing.join(", ")}`);
	}
	return stop;
});

const graph = {
	version: "1.0.0",
	project: {
		name: path.basename(root),
		languages: [...langs],
		analyzedAt: new Date().toISOString(),
		gitCommitHash: getGitHead(),
	},
	nodes,
	edges,
	layers,
	tour,
};

fs.mkdirSync(outDir, { recursive: true });
fs.writeFileSync(outPath, `${JSON.stringify(graph, null, 2)}\n`, "utf8");
const elapsedMs = (performance.now() - startMs).toFixed(1);
console.log(`Wrote ${rel(outPath)}: ${nodes.length} nodes, ${edges.length} edges, ${layers.length} layers, ${tour.length} tour steps (${elapsedMs}ms)`);
