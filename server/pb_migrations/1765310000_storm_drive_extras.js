/// <reference path="../pb_data/types.d.ts" />
//
// Storm Drive extras (photo backup and offline files). Additive only: no data is changed.
//
//   files.size     bytes, so apps can show sizes without downloading
//   files.sha256   hex hash of the bytes; photo/folder backup uses it to skip duplicates
//   files.takenAt  when a photo or video was taken (or a backed-up file last changed)
//   files.source   which device backed it up, e.g. "Galaxy S25" (empty for normal uploads)
//   files.file     gets a 320x320 thumbnail size, so the Photos grid loads small previews,
//                  and a 2 GB limit (was 500 MB) so phone videos fit
//
// Put it in PocketBase's pb_migrations folder and restart PocketBase; it runs once.

migrate((app) => {
  const files = app.findCollectionByNameOrId("files");
  if (!files.fields.getByName("size")) {
    files.fields.add(new NumberField({ name: "size", required: false, onlyInt: true, min: 0 }));
  }
  if (!files.fields.getByName("sha256")) {
    files.fields.add(new TextField({ name: "sha256", required: false, max: 64 }));
  }
  if (!files.fields.getByName("takenAt")) {
    files.fields.add(new DateField({ name: "takenAt", required: false }));
  }
  if (!files.fields.getByName("source")) {
    files.fields.add(new TextField({ name: "source", required: false, max: 100 }));
  }
  const file = files.fields.getByName("file");
  file.thumbs = ["320x320"];
  file.maxSize = 2147483648;
  files.addIndex("idx_files_sha256", false, "`sha256`", "");
  app.save(files);
}, (app) => {
  const files = app.findCollectionByNameOrId("files");
  for (const name of ["size", "sha256", "takenAt", "source"]) files.fields.removeByName(name);
  files.removeIndex("idx_files_sha256");
  const file = files.fields.getByName("file");
  file.thumbs = [];
  file.maxSize = 524288000;
  app.save(files);
});
