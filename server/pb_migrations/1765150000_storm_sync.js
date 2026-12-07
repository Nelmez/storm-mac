/// <reference path="../pb_data/types.d.ts" />
//
// Storm sync migration (for PocketBase v0.23 or newer).
//
// What it does to the existing Hub schema, without touching your data:
//   1. projects, events, tasks, files: adds a `deleted` date (soft delete), makes sure
//      `created`/`updated` autodate fields exist, and indexes (updated, id) for sync.
//   2. events: adds `timezone` (IANA name) and `exceptions` (JSON array of skipped
//      occurrence dates, "yyyy-MM-dd" in the event's time zone).
//   3. folders: new collection so empty folders sync (Hub kept them in the browser).
//   4. users: turns off public sign-up. Create accounts in the admin dashboard instead.
//
// Put this file in the `pb_migrations` folder next to the pocketbase binary and
// restart PocketBase; it runs once automatically.

const AUTH_RULE = "@request.auth.id != ''";
const SYNCED = ["projects", "events", "tasks", "files"];

function ensureSyncFields(collection) {
  if (!collection.fields.getByName("deleted")) {
    collection.fields.add(new DateField({ name: "deleted", required: false }));
  }
  if (!collection.fields.getByName("created")) {
    collection.fields.add(new AutodateField({ name: "created", onCreate: true, onUpdate: false }));
  }
  if (!collection.fields.getByName("updated")) {
    collection.fields.add(new AutodateField({ name: "updated", onCreate: true, onUpdate: true }));
  }
  collection.addIndex("idx_" + collection.name + "_sync", false, "`updated`, `id`", "");
}

migrate((app) => {
  for (const name of SYNCED) {
    const c = app.findCollectionByNameOrId(name);
    ensureSyncFields(c);
    if (name === "events" && !c.fields.getByName("timezone")) {
      c.fields.add(new TextField({ name: "timezone", required: false }));
    }
    if (name === "events" && !c.fields.getByName("exceptions")) {
      c.fields.add(new JSONField({ name: "exceptions", required: false }));
    }
    app.save(c);
  }

  let folders = null;
  try { folders = app.findCollectionByNameOrId("folders"); } catch (_) {}
  if (!folders) {
    folders = new Collection({
      type: "base",
      name: "folders",
      listRule: AUTH_RULE,
      viewRule: AUTH_RULE,
      createRule: AUTH_RULE,
      updateRule: AUTH_RULE,
      deleteRule: AUTH_RULE,
      fields: [{ name: "path", type: "text", required: true }],
    });
    ensureSyncFields(folders);
    app.save(folders);
  }

  // Storm is single-user: nobody can sign up through the API any more.
  const users = app.findCollectionByNameOrId("users");
  users.createRule = null;
  app.save(users);
}, (app) => {
  // Undo: drop what this migration added (your records stay).
  try { app.delete(app.findCollectionByNameOrId("folders")); } catch (_) {}
  for (const name of SYNCED) {
    const c = app.findCollectionByNameOrId(name);
    c.fields.removeByName("deleted");
    if (name === "events") { c.fields.removeByName("timezone"); c.fields.removeByName("exceptions"); }
    c.removeIndex("idx_" + name + "_sync");
    app.save(c);
  }
  const users = app.findCollectionByNameOrId("users");
  users.createRule = "";
  app.save(users);
});
