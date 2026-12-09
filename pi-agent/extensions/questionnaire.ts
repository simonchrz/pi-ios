/**
 * Questionnaire Tool - Unified tool for asking single or multiple questions
 *
 * Single question: simple options list
 * Multiple questions: tab bar navigation between questions
 *
 * PiRC: Der Fragebogen meldet sich zusätzlich auf pis Event-Bus mit den
 * Ereignissen von rpiv-ask-user-question (rpiv:ask-user:prompt, :blocked,
 * :answer, :answer-result). Die pirc-extension reicht ihn darüber als
 * Fragebogen an ihre Clients (pi-App) weiter und gibt deren Antworten
 * zurück. Die erste Antwort gewinnt, Terminal oder Client; eine
 * Client-Antwort schließt den Dialog im Terminal.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import {
	Editor,
	type EditorTheme,
	Key,
	matchesKey,
	Text,
	visibleWidth,
	wrapTextWithAnsi,
} from "@earendil-works/pi-tui";
import { Type } from "typebox";

// Types
interface QuestionOption {
	value: string;
	label: string;
	description?: string;
}

type RenderOption = QuestionOption & { isOther?: boolean };

interface Question {
	id: string;
	label: string;
	prompt: string;
	options: QuestionOption[];
	allowOther: boolean;
}

interface Answer {
	id: string;
	value: string;
	label: string;
	wasCustom: boolean;
	index?: number;
	note?: string;
}

interface QuestionnaireResult {
	questions: Question[];
	answers: Answer[];
	cancelled: boolean;
	note?: string;
}

// rpiv-ask-user-question's Ereignisse, wie die pirc-extension sie kennt.
const ASK_PROMPT = "rpiv:ask-user:prompt";
const ASK_BLOCKED = "rpiv:ask-user:blocked";
const ASK_ANSWER = "rpiv:ask-user:answer";
const ASK_RESULT = "rpiv:ask-user:answer-result";

// Eine Client-Antwort, wie die pirc-extension sie schickt.
interface ClientAnswer {
	toolCallId?: string;
	requestId?: string;
	cancel?: boolean;
	answers?: { questionIndex?: number; optionIndexes?: number[]; text?: string; notes?: string }[];
	globalNote?: string;
}

// Die offenen Fragebögen je Tool-Call.
interface OpenQuestionnaire {
	questions: Question[];
	// Nimmt das Ergebnis, wenn noch keines feststeht.
	settle(result: QuestionnaireResult): boolean;
}

// Eine Client-Antwort als Ergebnis, oder warum sie nicht passt.
function clientResult(questions: Question[], d: ClientAnswer): QuestionnaireResult | string {
	if (d.cancel === true) return { questions, answers: [], cancelled: true };
	const given = Array.isArray(d.answers) ? d.answers : [];
	if (given.length !== questions.length) return `${questions.length} Antworten erwartet, ${given.length} bekommen`;
	const answers: Answer[] = [];
	for (const a of given) {
		const i = a.questionIndex;
		const q = typeof i === "number" ? questions[i] : undefined;
		if (!q || answers.some((x) => x.id === q.id)) return "Antwort auf eine unbekannte oder doppelte Frage";
		const note = typeof a.notes === "string" && a.notes.trim() ? a.notes.trim() : undefined;
		const text = typeof a.text === "string" ? a.text.trim() : "";
		const picked = Array.isArray(a.optionIndexes) ? a.optionIndexes : [];
		if (text && q.allowOther) {
			answers.push({ id: q.id, value: text, label: text, wasCustom: true, ...(note ? { note } : {}) });
			continue;
		}
		if (picked.length > 1) return `bei „${q.label}“ ist nur eine Antwort möglich`;
		const option = picked.length === 1 ? q.options[picked[0]!] : undefined;
		if (!option) return text ? `bei „${q.label}“ ist keine eigene Antwort erlaubt` : `„${q.label}“ ist nicht beantwortet`;
		answers.push({ id: q.id, value: option.value, label: option.label, wasCustom: false, index: picked[0]! + 1, ...(note ? { note } : {}) });
	}
	const note = typeof d.globalNote === "string" && d.globalNote.trim() ? d.globalNote.trim() : undefined;
	return { questions, answers, cancelled: false, ...(note ? { note } : {}) };
}

// Schema
const QuestionOptionSchema = Type.Object({
	value: Type.String({ description: "The value returned when selected" }),
	label: Type.String({ description: "Display label for the option" }),
	description: Type.Optional(Type.String({ description: "Optional description shown below label" })),
});

const QuestionSchema = Type.Object({
	id: Type.String({ description: "Unique identifier for this question" }),
	label: Type.Optional(
		Type.String({
			description: "Short contextual label for tab bar, e.g. 'Scope', 'Priority' (defaults to Q1, Q2)",
		}),
	),
	prompt: Type.String({ description: "The full question text to display" }),
	options: Type.Array(QuestionOptionSchema, { description: "Available options to choose from" }),
	allowOther: Type.Optional(Type.Boolean({ description: "Allow 'Type something' option (default: true)" })),
});

const QuestionnaireParams = Type.Object({
	questions: Type.Array(QuestionSchema, { description: "Questions to ask the user" }),
});

function errorResult(
	message: string,
	questions: Question[] = [],
): { content: { type: "text"; text: string }[]; details: QuestionnaireResult } {
	return {
		content: [{ type: "text", text: message }],
		details: { questions, answers: [], cancelled: true },
	};
}

export default function questionnaire(pi: ExtensionAPI) {
	const open = new Map<string, OpenQuestionnaire>();

	// Antworten von Clients über die pirc-extension. Sie wartet synchron auf
	// das Urteil (answer-result).
	pi.events.on(ASK_ANSWER, (data) => {
		const d = (typeof data === "object" && data !== null ? data : {}) as ClientAnswer;
		const verdict = (ok: boolean, code?: string, reason?: string) =>
			pi.events.emit(ASK_RESULT, {
				ok,
				requestId: d.requestId,
				toolCallId: d.toolCallId,
				...(code ? { code, reason: reason ?? code } : {}),
			});
		const entry = typeof d.toolCallId === "string" ? open.get(d.toolCallId) : undefined;
		if (!entry) return verdict(false, "not_found");
		const result = clientResult(entry.questions, d);
		if (typeof result === "string") return verdict(false, "invalid_answer", result);
		if (!entry.settle(result)) return verdict(false, "not_found");
		verdict(true);
	});

	pi.registerTool({
		name: "questionnaire",
		label: "Questionnaire",
		description:
			"Ask the user one or more questions. Use for clarifying requirements, getting preferences, or confirming decisions. For single questions, shows a simple option list. For multiple questions, shows a tab-based interface.",
		parameters: QuestionnaireParams,

		async execute(toolCallId, params, _signal, _onUpdate, ctx) {
			if (ctx.mode !== "tui") {
				return errorResult("Error: UI not available (running in non-interactive mode)");
			}
			if (params.questions.length === 0) {
				return errorResult("Error: No questions provided");
			}

			// Normalize questions with defaults
			const questions: Question[] = params.questions.map((q, i) => ({
				...q,
				label: q.label || `Q${i + 1}`,
				allowOther: q.allowOther !== false,
			}));

			const isMulti = questions.length > 1;
			const totalTabs = questions.length + 1; // questions + Submit

			// Das Ergebnis, sobald eines feststeht, aus dem Terminal oder von
			// einem Client; ein Client-Ergebnis schließt den Dialog.
			let settled: QuestionnaireResult | undefined;
			let closeDialog: ((r: QuestionnaireResult) => void) | undefined;
			let fromClient!: (r: QuestionnaireResult) => void;
			const clientAnswered = new Promise<QuestionnaireResult>((resolve) => {
				fromClient = resolve;
			});
			const settle = (r: QuestionnaireResult): boolean => {
				if (settled) return false;
				settled = r;
				open.delete(toolCallId);
				fromClient(r);
				closeDialog?.(r);
				return true;
			};
			open.set(toolCallId, { questions, settle });
			pi.events.emit(ASK_PROMPT, {
				toolCallId,
				questions: questions.map((q) => ({
					header: q.label,
					question: q.prompt,
					multiSelect: false,
					options: q.options.map((o) => ({ label: o.label, description: o.description ?? "", hasPreview: false })),
				})),
			});
			pi.events.emit(ASK_BLOCKED, { active: true, toolCallId });

			let result: QuestionnaireResult;
			try {
				const shown = ctx.ui.custom<QuestionnaireResult>((tui, theme, _kb, finish) => {
					closeDialog = finish;
					if (settled) finish(settled);
					const done = (r: QuestionnaireResult) => {
						settle(r);
					};
					// State
					let currentTab = 0;
					let optionIndex = 0;
					let inputMode = false;
					let inputQuestionId: string | null = null;
					let cachedLines: string[] | undefined;
					const answers = new Map<string, Answer>();

					// Editor for "Type something" option
					const editorTheme: EditorTheme = {
						borderColor: (s) => theme.fg("accent", s),
						selectList: {
							selectedPrefix: (t) => theme.fg("accent", t),
							selectedText: (t) => theme.fg("accent", t),
							description: (t) => theme.fg("muted", t),
							scrollInfo: (t) => theme.fg("dim", t),
							noMatch: (t) => theme.fg("warning", t),
						},
					};
					const editor = new Editor(tui, editorTheme);

					// Helpers
					function refresh() {
						cachedLines = undefined;
						tui.requestRender();
					}

					function submit(cancelled: boolean) {
						done({ questions, answers: Array.from(answers.values()), cancelled });
					}

					function currentQuestion(): Question | undefined {
						return questions[currentTab];
					}

					function currentOptions(): RenderOption[] {
						const q = currentQuestion();
						if (!q) return [];
						const opts: RenderOption[] = [...q.options];
						if (q.allowOther) {
							opts.push({ value: "__other__", label: "Type something.", isOther: true });
						}
						return opts;
					}

					function allAnswered(): boolean {
						return questions.every((q) => answers.has(q.id));
					}

					function advanceAfterAnswer() {
						if (!isMulti) {
							submit(false);
							return;
						}
						if (currentTab < questions.length - 1) {
							currentTab++;
						} else {
							currentTab = questions.length; // Submit tab
						}
						optionIndex = 0;
						refresh();
					}

					function saveAnswer(questionId: string, value: string, label: string, wasCustom: boolean, index?: number) {
						answers.set(questionId, { id: questionId, value, label, wasCustom, index });
					}

					// Editor submit callback
					editor.onSubmit = (value) => {
						if (!inputQuestionId) return;
						const trimmed = value.trim() || "(no response)";
						saveAnswer(inputQuestionId, trimmed, trimmed, true);
						inputMode = false;
						inputQuestionId = null;
						editor.setText("");
						advanceAfterAnswer();
					};

					function handleInput(data: string) {
						// Input mode: route to editor
						if (inputMode) {
							if (matchesKey(data, Key.escape)) {
								inputMode = false;
								inputQuestionId = null;
								editor.setText("");
								refresh();
								return;
							}
							editor.handleInput(data);
							refresh();
							return;
						}

						const q = currentQuestion();
						const opts = currentOptions();

						// Tab navigation (multi-question only)
						if (isMulti) {
							if (matchesKey(data, Key.tab) || matchesKey(data, Key.right)) {
								currentTab = (currentTab + 1) % totalTabs;
								optionIndex = 0;
								refresh();
								return;
							}
							if (matchesKey(data, Key.shift("tab")) || matchesKey(data, Key.left)) {
								currentTab = (currentTab - 1 + totalTabs) % totalTabs;
								optionIndex = 0;
								refresh();
								return;
							}
						}

						// Submit tab
						if (currentTab === questions.length) {
							if (matchesKey(data, Key.enter) && allAnswered()) {
								submit(false);
							} else if (matchesKey(data, Key.escape)) {
								submit(true);
							}
							return;
						}

						// Option navigation
						if (matchesKey(data, Key.up)) {
							optionIndex = Math.max(0, optionIndex - 1);
							refresh();
							return;
						}
						if (matchesKey(data, Key.down)) {
							optionIndex = Math.min(opts.length - 1, optionIndex + 1);
							refresh();
							return;
						}

						// Select option
						if (matchesKey(data, Key.enter) && q) {
							const opt = opts[optionIndex];
							if (opt.isOther) {
								inputMode = true;
								inputQuestionId = q.id;
								editor.setText("");
								refresh();
								return;
							}
							saveAnswer(q.id, opt.value, opt.label, false, optionIndex + 1);
							advanceAfterAnswer();
							return;
						}

						// Cancel
						if (matchesKey(data, Key.escape)) {
							submit(true);
						}
					}

					function render(width: number): string[] {
						if (cachedLines) return cachedLines;

						const lines: string[] = [];
						const renderWidth = Math.max(1, width);
						const q = currentQuestion();
						const opts = currentOptions();

						function addWrapped(text: string) {
							lines.push(...wrapTextWithAnsi(text, renderWidth));
						}

						function addWrappedWithPrefix(prefix: string, text: string) {
							const prefixWidth = visibleWidth(prefix);
							if (prefixWidth >= renderWidth) {
								addWrapped(prefix + text);
								return;
							}
							const wrapped = wrapTextWithAnsi(text, renderWidth - prefixWidth);
							const continuationPrefix = " ".repeat(prefixWidth);
							for (let i = 0; i < wrapped.length; i++) {
								lines.push(`${i === 0 ? prefix : continuationPrefix}${wrapped[i]}`);
							}
						}

						lines.push(theme.fg("accent", "─".repeat(renderWidth)));

						// Tab bar (multi-question only)
						if (isMulti) {
							const tabs: string[] = ["← "];
							for (let i = 0; i < questions.length; i++) {
								const isActive = i === currentTab;
								const isAnswered = answers.has(questions[i].id);
								const lbl = questions[i].label;
								const box = isAnswered ? "■" : "□";
								const color = isAnswered ? "success" : "muted";
								const text = ` ${box} ${lbl} `;
								const styled = isActive ? theme.bg("selectedBg", theme.fg("text", text)) : theme.fg(color, text);
								tabs.push(`${styled} `);
							}
							const canSubmit = allAnswered();
							const isSubmitTab = currentTab === questions.length;
							const submitText = " ✓ Submit ";
							const submitStyled = isSubmitTab
								? theme.bg("selectedBg", theme.fg("text", submitText))
								: theme.fg(canSubmit ? "success" : "dim", submitText);
							tabs.push(`${submitStyled} →`);
							addWrappedWithPrefix(" ", tabs.join(""));
							lines.push("");
						}

						// Helper to render options list
						function renderOptions() {
							for (let i = 0; i < opts.length; i++) {
								const opt = opts[i];
								const selected = i === optionIndex;
								const isOther = opt.isOther === true;
								const prefix = selected ? theme.fg("accent", "> ") : "  ";
								const label = `${i + 1}. ${opt.label}${isOther && inputMode ? " ✎" : ""}`;
								const color = selected || (isOther && inputMode) ? "accent" : "text";

								addWrappedWithPrefix(prefix, theme.fg(color, label));
								if (opt.description) {
									addWrappedWithPrefix("     ", theme.fg("muted", opt.description));
								}
							}
						}

						// Content
						if (inputMode && q) {
							addWrappedWithPrefix(" ", theme.fg("text", q.prompt));
							lines.push("");
							// Show options for reference
							renderOptions();
							lines.push("");
							addWrappedWithPrefix(" ", theme.fg("muted", "Your answer:"));
							for (const line of editor.render(Math.max(1, renderWidth - 2))) {
								lines.push(` ${line}`);
							}
							lines.push("");
							addWrappedWithPrefix(" ", theme.fg("dim", "Enter to submit • Esc to cancel"));
						} else if (currentTab === questions.length) {
							addWrappedWithPrefix(" ", theme.fg("accent", theme.bold("Ready to submit")));
							lines.push("");
							for (const question of questions) {
								const answer = answers.get(question.id);
								if (answer) {
									const prefix = answer.wasCustom ? "(wrote) " : "";
									const summary = `${theme.fg("muted", `${question.label}: `)}${theme.fg("text", prefix + answer.label)}`;
									addWrappedWithPrefix(" ", summary);
								}
							}
							lines.push("");
							if (allAnswered()) {
								addWrappedWithPrefix(" ", theme.fg("success", "Press Enter to submit"));
							} else {
								const missing = questions
									.filter((q) => !answers.has(q.id))
									.map((q) => q.label)
									.join(", ");
								addWrappedWithPrefix(" ", theme.fg("warning", `Unanswered: ${missing}`));
							}
						} else if (q) {
							addWrappedWithPrefix(" ", theme.fg("text", q.prompt));
							lines.push("");
							renderOptions();
						}

						lines.push("");
						if (!inputMode) {
							const help = isMulti
								? "Tab/←→ navigate • ↑↓ select • Enter confirm • Esc cancel"
								: "↑↓ navigate • Enter select • Esc cancel";
							addWrappedWithPrefix(" ", theme.fg("dim", help));
						}
						lines.push(theme.fg("accent", "─".repeat(renderWidth)));

						cachedLines = lines;
						return lines;
					}

					return {
						render,
						invalidate: () => {
							cachedLines = undefined;
						},
						handleInput,
					};
				});
				result = await Promise.race([clientAnswered, shown]);
			} finally {
				open.delete(toolCallId);
				pi.events.emit(ASK_BLOCKED, { active: false, toolCallId });
			}

			if (result.cancelled) {
				return {
					content: [{ type: "text", text: "User cancelled the questionnaire" }],
					details: result,
				};
			}

			const answerLines = result.answers.map((a) => {
				const qLabel = questions.find((q) => q.id === a.id)?.label || a.id;
				const note = a.note ? ` (note: ${a.note})` : "";
				if (a.wasCustom) {
					return `${qLabel}: user wrote: ${a.label}${note}`;
				}
				return `${qLabel}: user selected: ${a.index}. ${a.label}${note}`;
			});
			if (result.note) answerLines.push(`Note: ${result.note}`);

			return {
				content: [{ type: "text", text: answerLines.join("\n") }],
				details: result,
			};
		},

		renderCall(args, theme, _context) {
			const qs = (args.questions as Question[]) || [];
			const count = qs.length;
			const labels = qs.map((q) => q.label || q.id).join(", ");
			let text = theme.fg("toolTitle", theme.bold("questionnaire "));
			text += theme.fg("muted", `${count} question${count !== 1 ? "s" : ""}`);
			if (labels) {
				text += theme.fg("dim", ` (${labels})`);
			}
			return new Text(text, 0, 0);
		},

		renderResult(result, _options, theme, _context) {
			const details = result.details as QuestionnaireResult | undefined;
			if (!details) {
				const text = result.content[0];
				return new Text(text?.type === "text" ? text.text : "", 0, 0);
			}
			if (details.cancelled) {
				return new Text(theme.fg("warning", "Cancelled"), 0, 0);
			}
			const lines = details.answers.map((a) => {
				if (a.wasCustom) {
					return `${theme.fg("success", "✓ ")}${theme.fg("accent", a.id)}: ${theme.fg("muted", "(wrote) ")}${a.label}`;
				}
				const display = a.index ? `${a.index}. ${a.label}` : a.label;
				return `${theme.fg("success", "✓ ")}${theme.fg("accent", a.id)}: ${display}`;
			});
			return new Text(lines.join("\n"), 0, 0);
		},
	});
}
