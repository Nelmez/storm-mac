// Storm MCP server logic, loaded by storm_mcp.pb.js. Runs inside PocketBase's JS engine,
// so it talks to the database directly and every change syncs to the apps like any edit.
//
// Data rules follow docs/SYNC-SPEC.md: soft delete via `deleted`, task `due` at local noon,
// events as UTC instants, all-day events from 00:00 to 23:59:59 local, recurrence JSON
// {frequency, interval, endDate} expanded from the first start, `exceptions` as yyyy-MM-dd.
// "Local" means the Mac's time zone (the one PocketBase runs in).

const SERVER_INFO = { name: "storm", title: "Storm", version: "1.0.0" };
const PROTOCOLS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const MAX_OCCURRENCES = 500;

// ---------- config & auth ----------

function loadConfig() {
  const path = `${__hooks}/../storm_mcp.json`;
  try {
    const raw = toString($os.readFile(path));
    const cfg = JSON.parse(raw);
    if (!cfg || typeof cfg.token !== "string" || cfg.token.length < 32) return null;
    return cfg;
  } catch (_) {
    return null;
  }
}

function authorized(e, cfg) {
  const key = e.request.pathValue("key");
  if (key) return $security.equal(key, cfg.token);
  const header = e.request.header.get("Authorization") || "";
  const m = /^Bearer\s+(.+)$/i.exec(header.trim());
  if (!m) return false;
  return $security.equal(m[1].trim(), cfg.token);
}

// ---------- small helpers ----------

class UserError extends Error {}

function fail(msg) { throw new UserError(msg); }

function pad(n, w) { let s = String(Math.abs(n)); while (s.length < (w || 2)) s = "0" + s; return s; }

/** Date -> PocketBase datetime text (UTC). */
function pbDate(d) {
  return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())} ` +
    `${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}:${pad(d.getUTCSeconds())}.${pad(d.getUTCMilliseconds(), 3)}Z`;
}

/** PocketBase datetime text -> Date (or null). */
function parsePb(s) {
  if (!s) return null;
  const d = new Date(String(s).trim().replace(" ", "T"));
  return isNaN(d.getTime()) ? null : d;
}

function offsetText(d) {
  const off = -d.getTimezoneOffset();
  return `${off >= 0 ? "+" : "-"}${pad(Math.floor(Math.abs(off) / 60))}:${pad(Math.abs(off) % 60)}`;
}

/** Local "yyyy-MM-dd". */
function dayKey(d) { return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; }

/** Local "yyyy-MM-ddTHH:mm+01:00". */
function localText(d) {
  return `${dayKey(d)}T${pad(d.getHours())}:${pad(d.getMinutes())}${offsetText(d)}`;
}

const WEEKDAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

/**
 * Parses "yyyy-MM-dd", "yyyy-MM-ddTHH:mm[:ss]" (local time) or the same with "Z" / "+01:00".
 * Returns { date, hasTime }.
 */
function parseInput(value, field) {
  if (typeof value !== "string" || !value.trim()) fail(`${field} must be a date like 2026-12-10 or 2026-12-10T14:30.`);
  const s = value.trim();
  let m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (m) {
    const d = new Date(+m[1], +m[2] - 1, +m[3], 0, 0, 0, 0);
    if (d.getMonth() !== +m[2] - 1) fail(`${field}: ${s} is not a real date.`);
    return { date: d, hasTime: false };
  }
  m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(Z|[+-]\d{2}:?\d{2})?$/i.exec(s);
  if (!m) fail(`${field}: could not read "${s}". Use 2026-12-10 or 2026-12-10T14:30.`);
  if (+m[4] > 23 || +m[5] > 59) fail(`${field}: ${s} is not a real time.`);
  let d;
  if (m[7]) {
    d = new Date(s.replace(" ", "T"));
  } else {
    d = new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +(m[6] || 0), 0);
  }
  if (isNaN(d.getTime())) fail(`${field}: could not read "${s}".`);
  return { date: d, hasTime: true };
}

function startOfDay(d) { return new Date(d.getFullYear(), d.getMonth(), d.getDate(), 0, 0, 0, 0); }
function endOfDay(d) { return new Date(d.getFullYear(), d.getMonth(), d.getDate(), 23, 59, 59, 0); }
function noon(d) { return new Date(d.getFullYear(), d.getMonth(), d.getDate(), 12, 0, 0, 0); }

function jsonField(record, name) {
  const raw = record.getString(name);
  if (!raw || raw === "null") return null;
  try { return JSON.parse(raw); } catch (_) { return null; }
}

function str(v) { return v === undefined || v === null ? "" : String(v); }

function has(args, k) { return Object.prototype.hasOwnProperty.call(args, k) && args[k] !== undefined && args[k] !== null; }

function randomId() { return $security.randomStringWithAlphabet(15, "abcdefghijklmnopqrstuvwxyz0123456789"); }

function findLive(collection, id, label) {
  if (typeof id !== "string" || !/^[a-z0-9]{15}$/.test(id)) fail(`${label} id "${id}" is not valid.`);
  let r;
  try { r = $app.findRecordById(collection, id); } catch (_) { fail(`No ${label} with id ${id}.`); }
  if (r.getString("deleted")) fail(`The ${label} ${id} was deleted.`);
  return r;
}

function checkProject(id) {
  if (!id) return "";
  findLive("projects", id, "project");
  return id;
}

function checkSubject(id) {
  if (!id) return "";
  try { findLive("subjects", id, "subject"); } catch (err) {
    if (err instanceof UserError) throw err;
    fail("Subjects are not set up on the server.");
  }
  return id;
}

function nameMaps() {
  const projects = {};
  for (const p of $app.findRecordsByFilter("projects", "deleted = ''", "name", 0, 0)) projects[p.id] = p.getString("name");
  const subjects = {};
  try {
    for (const s of $app.findRecordsByFilter("subjects", "deleted = ''", "name", 0, 0)) subjects[s.id] = s.getString("name");
  } catch (_) {}
  return { projects, subjects };
}

// ---------- tasks ----------

function taskOut(r, names) {
  const due = parsePb(r.getString("due"));
  const subtasks = jsonField(r, "subtasks") || [];
  const out = {
    id: r.id,
    title: r.getString("title"),
    completed: r.getBool("completed"),
    due: due ? dayKey(due) : null,
    priority: r.getString("priority") || "medium",
  };
  const notes = r.getString("notes");
  if (notes) out.notes = notes;
  const project = r.getString("project");
  if (project) out.project = { id: project, name: names.projects[project] || null };
  const subject = r.getString("subject");
  if (subject) out.subject = { id: subject, name: names.subjects[subject] || null };
  if (subtasks.length) out.subtasks = subtasks;
  return out;
}

function priorityArg(v) {
  if (v === undefined || v === null) return null;
  if (["low", "medium", "high"].indexOf(v) < 0) fail("priority must be low, medium or high.");
  return v;
}

function dueArg(v) {
  if (v === "" ) return "";
  return pbDate(noon(parseInput(v, "due").date));
}

function cleanTitles(list, field) {
  if (!Array.isArray(list)) fail(`${field} must be a list.`);
  return list.map((t) => str(t).trim()).filter((t) => t);
}

function listTasks(args) {
  const status = args.status || "open";
  const parts = ["deleted = ''"];
  const params = {};
  if (status === "open") parts.push("completed = false");
  else if (status === "completed") parts.push("completed = true");
  else if (status !== "all") fail("status must be open, completed or all.");
  if (has(args, "due_from")) { parts.push("due != '' && due >= {:df}"); params.df = pbDate(startOfDay(parseInput(args.due_from, "due_from").date)); }
  if (has(args, "due_to")) { parts.push("due != '' && due <= {:dt}"); params.dt = pbDate(endOfDay(parseInput(args.due_to, "due_to").date)); }
  if (args.no_due_date === true) parts.push("due = ''");
  if (has(args, "project_id")) { parts.push("project = {:p}"); params.p = args.project_id; }
  if (has(args, "subject_id")) { parts.push("subject = {:s}"); params.s = args.subject_id; }
  if (has(args, "search") && args.search) { parts.push("(title ~ {:q} || notes ~ {:q})"); params.q = args.search; }
  const limit = Math.min(Math.max(+args.limit || 100, 1), 500);
  const rows = $app.findRecordsByFilter("tasks", parts.join(" && "), "completed,due,-priority,title", limit + 1, 0, params);
  const names = nameMaps();
  // Sort: undated tasks after dated ones (SQLite puts '' first).
  const tasks = rows.slice(0, limit).map((r) => taskOut(r, names));
  tasks.sort((a, b) => {
    if (a.completed !== b.completed) return a.completed ? 1 : -1;
    if (!a.due !== !b.due) return a.due ? -1 : 1;
    return (a.due || "").localeCompare(b.due || "");
  });
  return { count: tasks.length, more: rows.length > limit, tasks };
}

function createTask(args) {
  const title = str(args.title).trim();
  if (!title) fail("title is required.");
  const col = $app.findCollectionByNameOrId("tasks");
  const r = new Record(col);
  r.set("id", randomId());
  r.set("title", title);
  r.set("notes", str(args.notes));
  r.set("completed", false);
  r.set("due", has(args, "due") ? dueArg(args.due) : "");
  r.set("priority", priorityArg(args.priority) || "medium");
  r.set("project", checkProject(args.project_id));
  if (col.fields.getByName("subject")) r.set("subject", checkSubject(args.subject_id));
  if (col.fields.getByName("subtasks")) {
    const subs = has(args, "subtasks") ? cleanTitles(args.subtasks, "subtasks") : [];
    r.set("subtasks", subs.map((t) => ({ id: randomId(), title: t, done: false })));
  }
  r.set("deleted", "");
  $app.save(r);
  return { created: taskOut($app.findRecordById("tasks", r.id), nameMaps()) };
}

function updateTask(args) {
  const r = findLive("tasks", args.id, "task");
  if (has(args, "title")) { const t = str(args.title).trim(); if (!t) fail("title cannot be empty."); r.set("title", t); }
  if (has(args, "notes")) r.set("notes", str(args.notes));
  if (has(args, "completed")) r.set("completed", args.completed === true);
  if (has(args, "due")) r.set("due", dueArg(args.due));
  if (has(args, "priority")) r.set("priority", priorityArg(args.priority));
  if (has(args, "project_id")) r.set("project", checkProject(args.project_id));
  if (has(args, "subject_id")) r.set("subject", checkSubject(args.subject_id));

  const subOps = ["add_subtasks", "complete_subtasks", "reopen_subtasks", "remove_subtasks", "rename_subtasks"];
  if (subOps.some((k) => has(args, k))) {
    let subs = jsonField(r, "subtasks") || [];
    const byRef = (ref) => {
      const s = str(ref).trim();
      const hit = subs.filter((x) => x.id === s || str(x.title).toLowerCase() === s.toLowerCase());
      if (!hit.length) fail(`No subtask "${s}" on this task.`);
      return hit[0];
    };
    if (has(args, "complete_subtasks")) for (const ref of args.complete_subtasks) byRef(ref).done = true;
    if (has(args, "reopen_subtasks")) for (const ref of args.reopen_subtasks) byRef(ref).done = false;
    if (has(args, "rename_subtasks")) for (const it of args.rename_subtasks) {
      const t = str(it && it.title).trim(); if (!t) fail("rename_subtasks needs a title.");
      byRef(it.id).title = t;
    }
    if (has(args, "remove_subtasks")) {
      const gone = args.remove_subtasks.map((ref) => byRef(ref).id);
      subs = subs.filter((x) => gone.indexOf(x.id) < 0);
    }
    if (has(args, "add_subtasks")) for (const t of cleanTitles(args.add_subtasks, "add_subtasks")) subs.push({ id: randomId(), title: t, done: false });
    r.set("subtasks", subs);
  }
  $app.save(r);
  return { updated: taskOut($app.findRecordById("tasks", r.id), nameMaps()) };
}

function deleteTask(args) {
  const r = findLive("tasks", args.id, "task");
  r.set("deleted", pbDate(new Date()));
  $app.save(r);
  return { deleted: { id: r.id, title: r.getString("title") } };
}

// ---------- events ----------

function addUnits(base, frequency, n) {
  const y = base.getFullYear(), mo = base.getMonth(), d = base.getDate();
  const h = base.getHours(), mi = base.getMinutes(), s = base.getSeconds(), ms = base.getMilliseconds();
  if (frequency === "daily") return new Date(y, mo, d + n, h, mi, s, ms);
  if (frequency === "weekly") return new Date(y, mo, d + 7 * n, h, mi, s, ms);
  // monthly: clamp to the month's last day (31 Jan -> 28 Feb -> 31 Mar)
  const target = new Date(y, mo + n, 1, h, mi, s, ms);
  const last = new Date(target.getFullYear(), target.getMonth() + 1, 0).getDate();
  return new Date(target.getFullYear(), target.getMonth(), Math.min(d, last), h, mi, s, ms);
}

function unitsBetween(a, b, frequency) {
  if (frequency === "monthly") return (b.getFullYear() - a.getFullYear()) * 12 + (b.getMonth() - a.getMonth());
  const days = Math.floor((b.getTime() - a.getTime()) / 86400000);
  return frequency === "weekly" ? Math.floor(days / 7) : days;
}

function eventInfo(r, names) {
  const start = parsePb(r.getString("start"));
  const end = parsePb(r.getString("end")) || start;
  const rec = jsonField(r, "recurrence");
  const out = { id: r.id, title: r.getString("title"), all_day: r.getBool("allDay") };
  const desc = r.getString("description");
  if (desc) out.description = desc;
  if (rec && rec.frequency && rec.frequency !== "none") {
    const until = parsePb(rec.endDate);
    out.repeat = { frequency: rec.frequency, interval: Math.max(1, +rec.interval || 1), until: until ? dayKey(until) : null };
  }
  const reminders = jsonField(r, "reminders");
  out.reminders = Array.isArray(reminders) && reminders.length ? reminders : "default";
  const ex = jsonField(r, "exceptions");
  if (Array.isArray(ex) && ex.length) out.skipped_dates = ex;
  const project = r.getString("project");
  if (project) out.project = { id: project, name: names.projects[project] || null };
  return { out, start, end, rec, exceptions: Array.isArray(ex) ? ex : [] };
}

function timeFields(start, end, allDay) {
  if (allDay) {
    const days = Math.round((startOfDay(end) - startOfDay(start)) / 86400000);
    return { date: dayKey(start), end_date: days > 0 ? dayKey(end) : undefined };
  }
  return { start: localText(start), end: localText(end), weekday: WEEKDAYS[start.getDay()] };
}

function eventSummary(r, names) {
  const info = eventInfo(r, names);
  return Object.assign({}, info.out, timeFields(info.start, info.end, info.out.all_day));
}

function expand(info, rangeStart, rangeEnd, out) {
  const { start, end, rec, exceptions } = info;
  if (!start) return;
  const duration = Math.max(0, end.getTime() - start.getTime());
  const freq = rec && rec.frequency;
  if (!freq || freq === "none") {
    if (start <= rangeEnd && end >= rangeStart) out.push({ s: start, e: end, info });
    return;
  }
  if (["daily", "weekly", "monthly"].indexOf(freq) < 0) return;
  const interval = Math.max(1, +rec.interval || 1);
  const until = parsePb(rec.endDate);
  let step = 0;
  if (start < rangeStart) step = Math.max(0, Math.floor(unitsBetween(start, rangeStart, freq) / interval) - 1);
  let guard = 0;
  while (guard++ < 5000) {
    const s = addUnits(start, freq, step * interval);
    if (until && s > until) break;
    if (s > rangeEnd) break;
    const e = new Date(s.getTime() + duration);
    if (e >= rangeStart && exceptions.indexOf(dayKey(s)) < 0) out.push({ s, e, info });
    step++;
  }
}

function listEvents(args) {
  const now = new Date();
  const from = has(args, "from") ? parseInput(args.from, "from") : { date: startOfDay(now), hasTime: false };
  const rangeStart = from.hasTime ? from.date : startOfDay(from.date);
  let rangeEnd;
  if (has(args, "to")) {
    const to = parseInput(args.to, "to");
    rangeEnd = to.hasTime ? to.date : endOfDay(to.date);
  } else {
    rangeEnd = endOfDay(new Date(rangeStart.getFullYear(), rangeStart.getMonth(), rangeStart.getDate() + 6));
  }
  if (rangeEnd < rangeStart) fail("to must be after from.");
  if (rangeEnd - rangeStart > 400 * 86400000) fail("Ask for at most about a year at a time.");

  // Repeating events can start long before the window, so filter only on start here.
  const parts = ["deleted = ''", "start <= {:re}"];
  const params = { re: pbDate(rangeEnd) };
  if (has(args, "search") && args.search) { parts.push("(title ~ {:q} || description ~ {:q})"); params.q = args.search; }
  if (has(args, "project_id")) { parts.push("project = {:p}"); params.p = args.project_id; }
  const rows = $app.findRecordsByFilter("events", parts.join(" && "), "start", 0, 0, params);
  const names = nameMaps();
  const occ = [];
  for (const r of rows) expand(eventInfo(r, names), rangeStart, rangeEnd, occ);
  occ.sort((a, b) => a.s - b.s || (a.info.out.all_day === b.info.out.all_day ? 0 : a.info.out.all_day ? -1 : 1));
  const items = occ.slice(0, MAX_OCCURRENCES).map((o) => {
    const item = Object.assign({ id: o.info.out.id, title: o.info.out.title }, timeFields(o.s, o.e, o.info.out.all_day));
    if (o.info.out.all_day) item.all_day = true;
    for (const k of ["description", "repeat", "project"]) if (o.info.out[k]) item[k] = o.info.out[k];
    if (o.info.out.repeat) item.occurrence_date = dayKey(o.s);
    return item;
  });
  return { from: localText(rangeStart), to: localText(rangeEnd), count: items.length, more: occ.length > MAX_OCCURRENCES, events: items };
}

function repeatArg(v) {
  if (v === null || v === "none") return null;
  if (typeof v !== "object") fail("repeat must be an object like {frequency: \"weekly\"}.");
  const f = v.frequency;
  if (!f || f === "none") return null;
  if (["daily", "weekly", "monthly"].indexOf(f) < 0) fail("repeat.frequency must be daily, weekly, monthly or none.");
  const interval = has(v, "interval") ? Math.floor(+v.interval) : 1;
  if (!(interval >= 1 && interval <= 99)) fail("repeat.interval must be between 1 and 99.");
  const until = has(v, "until") && v.until ? pbDate(endOfDay(parseInput(v.until, "repeat.until").date)) : null;
  return { frequency: f, interval, endDate: until };
}

function remindersArg(v) {
  if (v === "default") return [];
  if (!Array.isArray(v)) fail("reminders must be a list of minutes before start, e.g. [10, 60], or \"default\".");
  const out = [];
  for (const x of v) {
    const n = Math.floor(+x);
    if (!(n >= 0 && n <= 40320)) fail("Each reminder must be 0 to 40320 minutes before the start.");
    if (out.indexOf(n) < 0) out.push(n);
  }
  return out.sort((a, b) => a - b);
}

/** Works out start/end Dates from the args, falling back to the current values. */
function resolveTimes(args, current) {
  const allDay = has(args, "all_day") ? args.all_day === true : current ? current.allDay : false;
  let start, startHasTime;
  if (has(args, "start")) { const p = parseInput(args.start, "start"); start = p.date; startHasTime = p.hasTime; }
  else if (current) { start = current.start; startHasTime = !current.allDay; }
  else fail("start is required.");
  const isAllDay = allDay || (!has(args, "all_day") && !current && !startHasTime);

  let end;
  if (has(args, "end")) {
    const p = parseInput(args.end, "end");
    end = isAllDay ? endOfDay(p.date) : (p.hasTime ? p.date : fail("end needs a time, e.g. 2026-12-10T15:00."));
  } else if (current && !has(args, "start") && current.allDay === isAllDay) {
    end = current.end;
  } else if (current && current.allDay === isAllDay) {
    // keep the old length when only the start moves
    end = new Date(start.getTime() + Math.max(0, current.end - current.start));
  } else {
    end = isAllDay ? endOfDay(start) : new Date(start.getTime() + (has(args, "duration_minutes") ? 0 : 3600000));
  }
  if (isAllDay) { start = startOfDay(start); end = endOfDay(end); }
  else if (!startHasTime && has(args, "start")) fail("start needs a time (2026-12-10T14:30), or set all_day to true.");
  if (has(args, "duration_minutes") && !isAllDay) {
    const mins = Math.floor(+args.duration_minutes);
    if (!(mins > 0 && mins <= 60 * 24 * 14)) fail("duration_minutes must be between 1 and 20160.");
    end = new Date(start.getTime() + mins * 60000);
  }
  if (end < start) fail("The event ends before it starts.");
  return { start, end, allDay: isAllDay };
}

function createEvent(args, cfg) {
  const title = str(args.title).trim();
  if (!title) fail("title is required.");
  const t = resolveTimes(args, null);
  const r = new Record($app.findCollectionByNameOrId("events"));
  r.set("id", randomId());
  r.set("title", title);
  r.set("description", str(args.description));
  r.set("start", pbDate(t.start));
  r.set("end", pbDate(t.end));
  r.set("allDay", t.allDay);
  r.set("recurrence", has(args, "repeat") ? repeatArg(args.repeat) : null);
  r.set("reminders", has(args, "reminders") ? remindersArg(args.reminders) : []);
  r.set("project", checkProject(args.project_id));
  r.set("timezone", cfg.timezone || "Europe/Warsaw");
  r.set("exceptions", []);
  r.set("deleted", "");
  $app.save(r);
  return { created: eventSummary($app.findRecordById("events", r.id), nameMaps()) };
}

function updateEvent(args) {
  const r = findLive("events", args.id, "event");
  const cur = {
    start: parsePb(r.getString("start")),
    end: parsePb(r.getString("end")),
    allDay: r.getBool("allDay"),
  };
  if (has(args, "title")) { const t = str(args.title).trim(); if (!t) fail("title cannot be empty."); r.set("title", t); }
  if (has(args, "description")) r.set("description", str(args.description));
  if (["start", "end", "all_day", "duration_minutes"].some((k) => has(args, k))) {
    const t = resolveTimes(args, cur);
    r.set("start", pbDate(t.start)); r.set("end", pbDate(t.end)); r.set("allDay", t.allDay);
  }
  if (has(args, "repeat")) r.set("recurrence", repeatArg(args.repeat));
  if (has(args, "reminders")) r.set("reminders", remindersArg(args.reminders));
  if (has(args, "project_id")) r.set("project", checkProject(args.project_id));
  if (has(args, "skip_dates") || has(args, "unskip_dates")) {
    let ex = jsonField(r, "exceptions") || [];
    for (const d of has(args, "skip_dates") ? args.skip_dates : []) { const k = dayKey(parseInput(d, "skip_dates").date); if (ex.indexOf(k) < 0) ex.push(k); }
    for (const d of has(args, "unskip_dates") ? args.unskip_dates : []) { const k = dayKey(parseInput(d, "unskip_dates").date); ex = ex.filter((x) => x !== k); }
    ex.sort();
    r.set("exceptions", ex);
  }
  $app.save(r);
  return { updated: eventSummary($app.findRecordById("events", r.id), nameMaps()) };
}

function deleteEvent(args) {
  const r = findLive("events", args.id, "event");
  r.set("deleted", pbDate(new Date()));
  $app.save(r);
  return { deleted: { id: r.id, title: r.getString("title") } };
}

function getEvent(args) {
  return { event: eventSummary(findLive("events", args.id, "event"), nameMaps()) };
}

// ---------- projects & timetable ----------

function listProjects() {
  const projects = $app.findRecordsByFilter("projects", "deleted = ''", "name", 0, 0)
    .map((p) => ({ id: p.id, name: p.getString("name"), color: p.getString("color") }));
  return { projects };
}

function createProject(args) {
  const name = str(args.name).trim();
  if (!name) fail("name is required.");
  const color = args.color && /^#[0-9a-fA-F]{6}$/.test(args.color) ? args.color : "#5B6CFF";
  const r = new Record($app.findCollectionByNameOrId("projects"));
  r.set("id", randomId()); r.set("name", name); r.set("color", color); r.set("deleted", "");
  $app.save(r);
  return { created: { id: r.id, name, color } };
}

function getTimetable() {
  let subjects, lessons;
  try {
    subjects = $app.findRecordsByFilter("subjects", "deleted = ''", "name", 0, 0);
    lessons = $app.findRecordsByFilter("lessons", "deleted = ''", "weekday,start", 0, 0);
  } catch (_) {
    return { subjects: [], lessons: [], note: "The timetable is not set up on the server yet." };
  }
  const names = {};
  const subs = subjects.map((s) => {
    names[s.id] = s.getString("name");
    const o = { id: s.id, name: s.getString("name") };
    if (s.getString("teacher")) o.teacher = s.getString("teacher");
    if (s.getString("room")) o.room = s.getString("room");
    return o;
  });
  const days = ["", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
  const less = lessons.map((l) => {
    const o = { weekday: days[l.getInt("weekday")] || l.getInt("weekday"), start: l.getString("start"), end: l.getString("end"),
      subject: { id: l.getString("subject"), name: names[l.getString("subject")] || null } };
    if (l.getString("room")) o.room = l.getString("room");
    return o;
  }).filter((l) => l.subject.name);
  return { subjects: subs, lessons: less };
}

// ---------- tool table ----------

const DATE = "Local date yyyy-MM-dd";
const DATETIME = "Local date-time yyyy-MM-ddTHH:mm (Mac's time zone), or yyyy-MM-dd for all-day";
const ID = { type: "string", description: "15-character id from a list result" };
const SUBTASK_REFS = { type: "array", items: { type: "string" }, description: "Subtask ids or exact titles" };
const REPEAT = {
  type: ["object", "null"],
  description: "How the event repeats. null or {frequency:\"none\"} stops repeating.",
  properties: {
    frequency: { type: "string", enum: ["none", "daily", "weekly", "monthly"] },
    interval: { type: "integer", minimum: 1, maximum: 99, description: "Every N days/weeks/months (default 1)" },
    until: { type: ["string", "null"], description: `${DATE}; last day it can happen (inclusive). Omit for forever.` },
  },
  required: ["frequency"],
};
const REMINDERS = {
  description: "Minutes before start for notifications, e.g. [10, 60]. \"default\" uses each device's default (10 min).",
  anyOf: [{ type: "array", items: { type: "integer", minimum: 0 } }, { type: "string", enum: ["default"] }],
};

function ro(title) { return { title, readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false }; }
function rw(title, destructive) { return { title, readOnlyHint: false, destructiveHint: !!destructive, idempotentHint: false, openWorldHint: false }; }

const TOOLS = [
  {
    name: "list_tasks",
    description: "List Storm tasks. Defaults to open (not completed) tasks. Each task has a due date (day only), priority, optional project, school subject (homework) and subtasks.",
    annotations: ro("List tasks"),
    inputSchema: { type: "object", properties: {
      status: { type: "string", enum: ["open", "completed", "all"], description: "Default open" },
      due_from: { type: "string", description: `${DATE}; only tasks due on or after this day` },
      due_to: { type: "string", description: `${DATE}; only tasks due on or before this day (use with due_from=today for "due today")` },
      no_due_date: { type: "boolean", description: "Only tasks without a due date" },
      search: { type: "string", description: "Text to find in the title or notes" },
      project_id: ID, subject_id: ID,
      limit: { type: "integer", minimum: 1, maximum: 500, description: "Default 100" },
    } },
    run: listTasks,
  },
  {
    name: "create_task",
    description: "Add a task to Storm. It syncs to the user's phone, watch and Mac.",
    annotations: rw("Create task"),
    inputSchema: { type: "object", required: ["title"], properties: {
      title: { type: "string" },
      notes: { type: "string" },
      due: { type: "string", description: `${DATE} (tasks have no due time)` },
      priority: { type: "string", enum: ["low", "medium", "high"], description: "Default medium" },
      project_id: ID,
      subject_id: { type: "string", description: "School subject id from get_timetable, to mark this as homework" },
      subtasks: { type: "array", items: { type: "string" }, description: "Checklist items" },
    } },
    run: createTask,
  },
  {
    name: "update_task",
    description: "Change a task: edit fields, mark it done (completed=true) or not done, and add/check/uncheck/rename/remove subtasks. Only the fields you pass change. Pass due=\"\" to clear the due date, project_id=\"\" to clear the project.",
    annotations: rw("Update task"),
    inputSchema: { type: "object", required: ["id"], properties: {
      id: ID,
      title: { type: "string" }, notes: { type: "string" },
      completed: { type: "boolean" },
      due: { type: "string", description: `${DATE}, or "" to clear` },
      priority: { type: "string", enum: ["low", "medium", "high"] },
      project_id: { type: "string", description: "Project id, or \"\" to clear" },
      subject_id: { type: "string", description: "Subject id, or \"\" to clear" },
      add_subtasks: { type: "array", items: { type: "string" }, description: "New checklist items (titles)" },
      complete_subtasks: SUBTASK_REFS,
      reopen_subtasks: SUBTASK_REFS,
      remove_subtasks: SUBTASK_REFS,
      rename_subtasks: { type: "array", items: { type: "object", required: ["id", "title"], properties: { id: { type: "string" }, title: { type: "string" } } } },
    } },
    run: updateTask,
  },
  {
    name: "delete_task",
    description: "Delete a task (it disappears from all devices).",
    annotations: rw("Delete task", true),
    inputSchema: { type: "object", required: ["id"], properties: { id: ID } },
    run: deleteTask,
  },
  {
    name: "list_events",
    description: "List calendar events between two days, with repeating events expanded into each occurrence. Defaults to the next 7 days from today. Times are in the Mac's local time zone.",
    annotations: ro("List events"),
    inputSchema: { type: "object", properties: {
      from: { type: "string", description: `${DATE} or date-time; default today` },
      to: { type: "string", description: `${DATE} (inclusive) or date-time; default 7 days after from` },
      search: { type: "string", description: "Text to find in the title or description" },
      project_id: ID,
    } },
    run: listEvents,
  },
  {
    name: "get_event",
    description: "Show one event with its repeat rule, reminders and skipped dates.",
    annotations: ro("Get event"),
    inputSchema: { type: "object", required: ["id"], properties: { id: ID } },
    run: getEvent,
  },
  {
    name: "create_event",
    description: "Add a calendar event to Storm. For a timed event give start as yyyy-MM-ddTHH:mm and either end or duration_minutes (default 1 hour). For an all-day event give start as yyyy-MM-dd (and end as the last day for several days).",
    annotations: rw("Create event"),
    inputSchema: { type: "object", required: ["title", "start"], properties: {
      title: { type: "string" },
      start: { type: "string", description: DATETIME },
      end: { type: "string", description: `${DATETIME}; for all-day events the last day (inclusive)` },
      duration_minutes: { type: "integer", minimum: 1, description: "Instead of end, for timed events" },
      all_day: { type: "boolean" },
      description: { type: "string" },
      repeat: REPEAT,
      reminders: REMINDERS,
      project_id: ID,
    } },
    run: createEvent,
  },
  {
    name: "update_event",
    description: "Change an event. Only the fields you pass change; moving the start keeps the length. Changes apply to every occurrence of a repeating event. To cancel one occurrence of a repeating event, pass skip_dates with that day (unskip_dates brings it back).",
    annotations: rw("Update event"),
    inputSchema: { type: "object", required: ["id"], properties: {
      id: ID,
      title: { type: "string" }, description: { type: "string" },
      start: { type: "string", description: DATETIME },
      end: { type: "string", description: DATETIME },
      duration_minutes: { type: "integer", minimum: 1 },
      all_day: { type: "boolean" },
      repeat: REPEAT,
      reminders: REMINDERS,
      project_id: { type: "string", description: "Project id, or \"\" to clear" },
      skip_dates: { type: "array", items: { type: "string" }, description: `${DATE} occurrences to cancel` },
      unskip_dates: { type: "array", items: { type: "string" }, description: `${DATE} occurrences to restore` },
    } },
    run: updateEvent,
  },
  {
    name: "delete_event",
    description: "Delete an event, including all its repeats. To drop just one occurrence use update_event with skip_dates.",
    annotations: rw("Delete event", true),
    inputSchema: { type: "object", required: ["id"], properties: { id: ID } },
    run: deleteEvent,
  },
  {
    name: "list_projects",
    description: "List projects (colored groups that tasks and events can belong to).",
    annotations: ro("List projects"),
    inputSchema: { type: "object", properties: {} },
    run: listProjects,
  },
  {
    name: "create_project",
    description: "Add a project to group tasks and events.",
    annotations: rw("Create project"),
    inputSchema: { type: "object", required: ["name"], properties: {
      name: { type: "string" }, color: { type: "string", description: "Hex like #5B6CFF" },
    } },
    run: createProject,
  },
  {
    name: "get_timetable",
    description: "The user's weekly school timetable: subjects (with ids for homework tasks) and lessons by weekday. Lessons repeat every week and are not calendar events.",
    annotations: ro("Get timetable"),
    inputSchema: { type: "object", properties: {} },
    run: getTimetable,
  },
];

// ---------- JSON-RPC ----------

function instructions() {
  const now = new Date();
  return "Storm is the user's own tasks and calendar app (phone, watch and Mac). " +
    `Times are local to the user's Mac (UTC${offsetText(now)} right now; today is ${WEEKDAYS[now.getDay()]} ${dayKey(now)}). ` +
    "Pass dates as yyyy-MM-dd and times as yyyy-MM-ddTHH:mm without a zone. " +
    "Look up ids with list_tasks / list_events before updating or deleting. Deleting cannot be undone from here, so confirm first when unsure.";
}

function rpcResult(id, result) { return { jsonrpc: "2.0", id, result }; }
function rpcError(id, code, message) { return { jsonrpc: "2.0", id: id === undefined ? null : id, error: { code, message } }; }

function dispatch(msg, cfg) {
  if (!msg || typeof msg !== "object" || msg.jsonrpc !== "2.0" || typeof msg.method !== "string") {
    return rpcError(msg && msg.id, -32600, "Invalid request");
  }
  const isNotification = msg.id === undefined || msg.id === null;
  if (isNotification) return null;
  const params = msg.params || {};
  switch (msg.method) {
    case "initialize": {
      const asked = params.protocolVersion;
      return rpcResult(msg.id, {
        protocolVersion: PROTOCOLS.indexOf(asked) >= 0 ? asked : PROTOCOLS[0],
        capabilities: { tools: { listChanged: false } },
        serverInfo: SERVER_INFO,
        instructions: instructions(),
      });
    }
    case "ping":
      return rpcResult(msg.id, {});
    case "tools/list":
      return rpcResult(msg.id, { tools: TOOLS.map((t) => ({ name: t.name, title: t.annotations.title, description: t.description, inputSchema: t.inputSchema, annotations: t.annotations })) });
    case "tools/call": {
      const tool = TOOLS.filter((t) => t.name === params.name)[0];
      if (!tool) return rpcError(msg.id, -32602, `Unknown tool: ${params.name}`);
      try {
        const out = tool.run(params.arguments || {}, cfg);
        return rpcResult(msg.id, { content: [{ type: "text", text: JSON.stringify(out) }], structuredContent: out, isError: false });
      } catch (err) {
        const text = err instanceof UserError ? err.message : `Storm server error: ${err && err.message ? err.message : err}`;
        if (!(err instanceof UserError)) console.log("[storm-mcp]", params.name, text);
        return rpcResult(msg.id, { content: [{ type: "text", text }], isError: true });
      }
    }
    case "resources/list": return rpcResult(msg.id, { resources: [] });
    case "prompts/list": return rpcResult(msg.id, { prompts: [] });
    default:
      return rpcError(msg.id, -32601, `Method not found: ${msg.method}`);
  }
}

function handle(e) {
  const cfg = loadConfig();
  if (!cfg) return e.json(404, { error: "Storm MCP is not configured." });
  if (!authorized(e, cfg)) {
    // Path form: a wrong key looks like a missing page, so clients don't start an OAuth sign-in.
    if (e.request.pathValue("key")) return e.json(404, { error: "Not found." });
    e.response.header().set("WWW-Authenticate", 'Bearer realm="storm"');
    return e.json(401, { error: "Missing or wrong token." });
  }
  let body;
  try {
    body = JSON.parse(toString(e.request.body));
  } catch (_) {
    return e.json(400, rpcError(null, -32700, "Parse error"));
  }
  if (Array.isArray(body)) {
    const out = body.map((m) => dispatch(m, cfg)).filter((r) => r);
    return out.length ? e.json(200, out) : e.noContent(202);
  }
  const res = dispatch(body, cfg);
  return res ? e.json(200, res) : e.noContent(202);
}

module.exports = { handle };
