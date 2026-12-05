// Dedicated authorization-enabled MongoDB (port 27100) — first-start init.
//
// Runs once inside the image entrypoint's temporary NO-AUTH instance (before
// --auth/--keyFile are re-enabled), against MONGO_INITDB_DATABASE=admin. It
// creates the integration-test database so the least-privilege principal test
// (jupiter/apex #1121 AC-A / #954 AC-T4) has a home. The test creates its own
// ephemeral role, user and probe document, so no application data is seeded here.
//
// The neutral `_init_marker` collection mirrors scripts/init-per-project-dbs.sh:
// creating a collection is what makes the database durable.
const target = db.getSiblingDB("apex_it");
if (!target.getCollectionNames().includes("_init_marker")) {
  target.createCollection("_init_marker");
}
print("[mongo-auth] ensured database apex_it");
