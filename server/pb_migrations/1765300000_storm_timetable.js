/// <reference path="../pb_data/types.d.ts" />
//
// Storm timetable + subtasks migration (PocketBase v0.23 or newer). Runs after 1765150000_storm_sync.js.
//
//   1. subjects: new collection (name, color, teacher, room) for school subjects.
//   2. lessons:  new collection, one row per weekly lesson: subject id, weekday (1 = Monday .. 7 = Sunday),
//                start / end as "HH:mm" local wall-clock time, optional room (overrides the subject's room).
//   3. tasks:    `subject` (subject id, so a task can be homework for a subject) and
//                `subtasks` (JSON array of {"id": "...", "title": "...", "done": false}).
//
// Ids are plain text rather than relations, because the apps create records offline and push them in any order.
// Put this file in ~/StormServer/pb_migrations and restart PocketBase; it runs once. Existing data is untouched.

const AUTH_RULE = "@request.auth.id != ''";

function syncFields(collection) {
  collection.fields.add(new DateField({ name: "deleted", required: false }));
  collection.fields.add(new AutodateField({ name: "created", onCreate: true, onUpdate: false }));
  collection.fields.add(new AutodateField({ name: "updated", onCreate: true, onUpdate: true }));
  collection.addIndex("idx_" + collection.name + "_sync", false, "`updated`, `id`", "");
}

function newCollection(app, name, fields) {
  try { app.findCollectionByNameOrId(name); return; } catch (_) {}
  const c = new Collection({
    type: "base",
    name: name,
    listRule: AUTH_RULE,
    viewRule: AUTH_RULE,
    createRule: AUTH_RULE,
    updateRule: AUTH_RULE,
    deleteRule: AUTH_RULE,
    fields: fields,
  });
  syncFields(c);
  app.save(c);
}

migrate((app) => {
  newCollection(app, "subjects", [
    { name: "name", type: "text", required: true },
    { name: "color", type: "text" },
    { name: "teacher", type: "text" },
    { name: "room", type: "text" },
  ]);
  newCollection(app, "lessons", [
    { name: "subject", type: "text", required: true },
    { name: "weekday", type: "number", onlyInt: true, min: 1, max: 7 },
    { name: "start", type: "text" },
    { name: "end", type: "text" },
    { name: "room", type: "text" },
  ]);

  const tasks = app.findCollectionByNameOrId("tasks");
  if (!tasks.fields.getByName("subject")) tasks.fields.add(new TextField({ name: "subject", required: false }));
  if (!tasks.fields.getByName("subtasks")) tasks.fields.add(new JSONField({ name: "subtasks", required: false }));
  app.save(tasks);
}, (app) => {
  for (const name of ["lessons", "subjects"]) {
    try { app.delete(app.findCollectionByNameOrId(name)); } catch (_) {}
  }
  const tasks = app.findCollectionByNameOrId("tasks");
  tasks.fields.removeByName("subject");
  tasks.fields.removeByName("subtasks");
  app.save(tasks);
});
