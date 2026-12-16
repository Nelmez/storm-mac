/// <reference path="../pb_data/types.d.ts" />
//
// Storm task due times (PocketBase v0.23 or newer). Runs after 1766000000_storm_task_repeat.js.
//
//   tasks: `dueTime` (text, "HH:mm" local wall clock, empty = just the day)
//          `reminders` (JSON array of minutes before the due time; empty = remind at the due time)
//   See docs/SYNC-SPEC.md "Tasks".
//
// Put this file in ~/StormServer/pb_migrations and restart PocketBase; it runs once. Existing data is untouched.
// Without it PocketBase silently drops `dueTime` and `reminders`, so tasks won't remember their time.

migrate((app) => {
  const tasks = app.findCollectionByNameOrId("tasks");
  if (!tasks.fields.getByName("dueTime")) tasks.fields.add(new TextField({ name: "dueTime", required: false, max: 5 }));
  if (!tasks.fields.getByName("reminders")) tasks.fields.add(new JSONField({ name: "reminders", required: false }));
  app.save(tasks);
}, (app) => {
  const tasks = app.findCollectionByNameOrId("tasks");
  tasks.fields.removeByName("dueTime");
  tasks.fields.removeByName("reminders");
  app.save(tasks);
});
