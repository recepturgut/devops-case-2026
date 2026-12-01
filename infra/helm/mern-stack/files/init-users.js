// Runs once, on the first start of an empty data directory (mongo image's
// /docker-entrypoint-initdb.d mechanism), authenticated as the root user.
// Creates one user per component so that each one only gets what it needs:
//
//   app      readWrite on the backend database           (backend API)
//   etl      readWrite on the ETL database               (GitHub ETL job)
//   backup   built-in "backup" role  (read-only, mongodump)
//   restore  built-in "restore" role (mongorestore, only used by the restore job)
//
// Passwords come from environment variables; a user whose password is not set is skipped.
// Users live in the "admin" database, so clients connect with ?authSource=admin.

const env = process.env;
const appDb = env.MONGO_APP_DB || "mern_app";
const etlDb = env.MONGO_ETL_DB || "github_etl";

const users = [
  { user: env.MONGO_APP_USERNAME || "app", pwd: env.MONGO_APP_PASSWORD, roles: [{ role: "readWrite", db: appDb }] },
  { user: env.MONGO_ETL_USERNAME || "etl", pwd: env.MONGO_ETL_PASSWORD, roles: [{ role: "readWrite", db: etlDb }] },
  { user: env.MONGO_BACKUP_USERNAME || "backup", pwd: env.MONGO_BACKUP_PASSWORD, roles: [{ role: "backup", db: "admin" }] },
  { user: env.MONGO_RESTORE_USERNAME || "restore", pwd: env.MONGO_RESTORE_PASSWORD, roles: [{ role: "restore", db: "admin" }] },
];

const admin = db.getSiblingDB("admin");
for (const u of users) {
  if (!u.pwd) {
    print(`init-users: skipping "${u.user}" (no password provided)`);
    continue;
  }
  if (admin.getUser(u.user)) {
    admin.updateUser(u.user, { pwd: u.pwd, roles: u.roles });
    print(`init-users: updated "${u.user}"`);
  } else {
    admin.createUser({ user: u.user, pwd: u.pwd, roles: u.roles });
    print(`init-users: created "${u.user}" roles=${JSON.stringify(u.roles)}`);
  }
}
