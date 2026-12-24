import { buildApp } from './app.mjs';

const host = process.env.HOST || '0.0.0.0';
const port = Number(process.env.PORT || 3002);
const dbPath = process.env.DB_PATH || '/app/data/il_timesheet.db';

const app = buildApp({
  dbPath,
  logger: {
    level: process.env.LOG_LEVEL || 'info',
    redact: ['req.headers.authorization']
  }
});

let shuttingDown = false;
async function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  app.log.info({ signal }, 'Shutting down IL Timesheet backend cleanly');
  try {
    await app.close();
    process.exit(0);
  } catch (err) {
    app.log.error({ err }, 'Error during shutdown');
    process.exit(1);
  }
}

process.on('SIGINT', () => shutdown('SIGINT'));
process.on('SIGTERM', () => shutdown('SIGTERM'));

try {
  await app.listen({ host, port });
} catch (err) {
  app.log.error({ err }, 'Failed to start IL Timesheet backend');
  process.exit(1);
}
