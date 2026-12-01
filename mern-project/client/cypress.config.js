const { defineConfig } = require("cypress");

module.exports = defineConfig({
  e2e: {
    // Point the tests at any running environment:
    //   CYPRESS_BASE_URL=http://app.localhost npx cypress run
    baseUrl: process.env.CYPRESS_BASE_URL || "http://localhost:8080",
    specPattern: "cypress/e2e/**/*.cy.js",
    video: false,
    defaultCommandTimeout: 10000,
  },
});
