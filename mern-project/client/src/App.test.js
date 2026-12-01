import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import App from "./App";

beforeEach(() => {
  global.fetch = jest.fn(() =>
    Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ message: "OK", db: "up" }) })
  );
});

test("renders navigation and calls the relative /api path", async () => {
  render(
    <MemoryRouter initialEntries={["/"]}>
      <App />
    </MemoryRouter>
  );
  expect(screen.getByText("Create Record")).toBeInTheDocument();
  expect(await screen.findByTestId("api-status")).toHaveTextContent('"db":"up"');
  expect(global.fetch).toHaveBeenCalledWith("/api/healthcheck/", expect.any(Object));
});
