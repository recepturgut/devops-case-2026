// End-to-end user flow: home -> create -> list -> edit -> delete.
// Uses a unique name so it can run repeatedly against a shared environment and
// cleans up after itself (the original test asserted on "/" which shows the
// health page, so it could never pass, and its cleanup deleted an arbitrary row).
describe("MERN app user flows", () => {
  const name = `E2E-${Date.now()}`;

  it("home page shows the API status", () => {
    cy.visit("/");
    cy.contains("Create Record").should("exist");
    cy.get("[data-testid=api-status]").should("contain", '"db":"up"');
  });

  it("creates, edits and deletes a record", () => {
    cy.visit("/create");
    cy.get("#name").type(name);
    cy.get("#position").type("Position1");
    cy.get("#positionIntern").check({ force: true });
    cy.contains("Create person").click();

    cy.location("pathname").should("eq", "/records");
    cy.contains("tr", name).should("contain", "Position1").and("contain", "Intern");

    cy.contains("tr", name).contains("Edit").click();
    cy.get("#position").should("have.value", "Position1").clear().type("Position2");
    cy.get("#positionSenior").check({ force: true });
    cy.contains("Update Record").click();

    cy.location("pathname").should("eq", "/records");
    cy.contains("tr", name).should("contain", "Position2").and("contain", "Senior");

    cy.contains("tr", name).contains("Delete").click();
    cy.contains("tr", name).should("not.exist");
  });

  it("shows a validation error instead of silently succeeding", () => {
    cy.visit("/create");
    cy.contains("Create person").click();
    cy.get(".alert-danger").should("contain", "validation failed");
    cy.location("pathname").should("eq", "/create");
  });
});
