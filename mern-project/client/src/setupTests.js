import "@testing-library/jest-dom";
import { TextEncoder, TextDecoder } from "util";

// react-router v7 expects these Web APIs, which jsdom (Jest 27 via CRA) lacks.
global.TextEncoder ??= TextEncoder;
global.TextDecoder ??= TextDecoder;
