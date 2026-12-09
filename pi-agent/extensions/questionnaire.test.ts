import assert from "node:assert/strict";
import ext from "./questionnaire.ts";

const handlers = new Map<string, ((d: unknown) => void)[]>();
const events = {
  on(c: string, h: (d: unknown) => void) { handlers.set(c, [...(handlers.get(c) ?? []), h]); return () => {}; },
  emit(c: string, d: unknown) { for (const h of handlers.get(c) ?? []) h(d); },
};
let tool: any;
ext({ events, registerTool: (t: any) => (tool = t) } as any);

const log: [string, any][] = [];
for (const c of ["rpiv:ask-user:prompt", "rpiv:ask-user:blocked", "rpiv:ask-user:answer-result"]) events.on(c, (d) => log.push([c, d]));

let component: any;
const theme = { fg: (_: string, s: string) => s, bg: (_: string, s: string) => s, bold: (s: string) => s };
const ctx = { mode: "tui", ui: { custom: (f: any) => new Promise((res) => { component = f({ requestRender() {} }, theme, {}, res); }) } };
const params = { questions: [
  { id: "variante", label: "Variante", prompt: "Welche?", options: [{ value: "oq6e", label: "oQ6e" }, { value: "oq5e", label: "oQ5e", description: "kleiner" }] },
  { id: "warum", prompt: "Warum?", options: [{ value: "x", label: "X" }], allowOther: false },
] };

async function run(id: string, act: () => void) {
  log.length = 0;
  const p = tool.execute(id, params, undefined, undefined, ctx);
  await new Promise((r) => setTimeout(r, 0));
  act();
  return p;
}
const answer = (d: any) => { events.emit("rpiv:ask-user:answer", { requestId: "r", ...d }); return log.filter(([c]) => c.endsWith("answer-result")).at(-1)![1]; };

// 1: Client-Antwort mit Option, eigenem Text und Notizen
let v: any;
let r = await run("t1", () => {
  const prompt = log.find(([c]) => c.endsWith("prompt"))![1];
  assert.equal(prompt.toolCallId, "t1");
  assert.deepEqual(prompt.questions[0], { header: "Variante", question: "Welche?", multiSelect: false, options: [{ label: "oQ6e", description: "", hasPreview: false }, { label: "oQ5e", description: "kleiner", hasPreview: false }] });
  assert.equal(prompt.questions[1].header, "Q2");
  v = answer({ toolCallId: "t1", answers: [{ questionIndex: 0, optionIndexes: [1] }] });
  assert.equal(v.ok, false); assert.equal(v.code, "invalid_answer");
  v = answer({ toolCallId: "t1", answers: [{ questionIndex: 0, optionIndexes: [1] }, { questionIndex: 1, text: "eigen" }] });
  assert.equal(v.ok, false, "allowOther false");
  v = answer({ toolCallId: "t1", answers: [{ questionIndex: 0, text: "eigene" , notes: "n1"}, { questionIndex: 1, optionIndexes: [0] }], globalNote: "g" });
  assert.equal(v.ok, true);
  v = answer({ toolCallId: "t1", answers: [] });
  assert.equal(v.code, "not_found");
});
assert.equal(r.details.cancelled, false);
assert.equal(r.content[0].text, "Variante: user wrote: eigene (note: n1)\nQ2: user selected: 1. X\nNote: g");
assert.deepEqual(log.filter(([c]) => c.endsWith("blocked")).map(([, d]) => d.active), [true, false]);
assert.equal(answer({ toolCallId: "t1", cancel: true }).code, "not_found");

// 2: Abbruch vom Client
r = await run("t2", () => assert.equal(answer({ toolCallId: "t2", cancel: true }).ok, true));
assert.equal(r.details.cancelled, true);

// 3: Terminal zuerst (Esc), dann Client
r = await run("t3", () => component.handleInput("\x1b"));
assert.equal(r.details.cancelled, true);
assert.equal(answer({ toolCallId: "t3", cancel: true }).code, "not_found");

// 4: Terminal: Enter wählt Option 1 bei Frage 1
r = await run("t4", () => { component.handleInput("\r"); component.handleInput("\r"); component.handleInput("\r"); });
console.log(r.content[0].text);
console.log("ok");
