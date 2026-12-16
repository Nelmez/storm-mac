/// <reference path="../pb_data/types.d.ts" />
//
// Storm repeating tasks (PocketBase v0.23 or newer). Runs after 1765300000_storm_timetable.js.
//
//   tasks: `recurrence` (JSON, same shape as events: {"frequency": "none|daily|weekly|monthly",
//          "interval": 1, "endDate": null}). See docs/SYNC-SPEC.md "Tasks".
//
// Put this file in ~/StormServer/pb_migrations and restart PocketBase; it runs once. Existing data is untouched.
// Without it PocketBase silently drops `recurrence`, so tasks won't remember that they repeat.

migrate((app) => {
  const tasks = app.findCollectionByNameOrId("tasks");
  if (!tasks.fields.getByName("recurrence")) tasks.fields.add(new JSONField({ name: "recurrence", required: false }));
  app.save(tasks);
}, (app) => {
  const tasks = app.findCollectionByNameOrId("tasks");
  tasks.fields.removeByName("recurrence");
  app.save(tasks);
});
