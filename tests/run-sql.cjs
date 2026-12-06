const { readFileSync } = require('node:fs');
const path = require('node:path');
const { PGlite } = require('@electric-sql/pglite');

async function runFile(db, filename, onPass) {
  const sections = readFileSync(filename, 'utf8').split(/^\\ir (.+)$/m);
  for (const [index, section] of sections.entries()) {
    if (index % 2) {
      await runFile(db, path.resolve(path.dirname(filename), section), onPass);
      continue;
    }
    for (const result of await db.exec(section)) {
      for (const row of result.rows) {
        if (row.check_case) onPass(row.check_case);
      }
    }
  }
}

async function main() {
  for (const suite of ['no-school.sql', 'extra-phone-hour.sql']) {
    const db = new PGlite();
    let passed = 0;
    try {
      await runFile(db, path.join(__dirname, suite), label => {
        console.log(label);
        passed++;
      });
      if (!passed) throw new Error('No assertions executed');
      console.log(`${suite}: ${passed} passed, 0 failed`);
    } finally {
      await db.close();
    }
  }
}
main().catch(error => {
  console.error('SQL: 1 failure, stopped at first error.', error.message);
  process.exitCode = 1;
});
