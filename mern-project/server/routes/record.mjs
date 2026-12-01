import express from "express";
import { getDb } from "../db/conn.mjs";
import { parseObjectId, validateRecord, HttpError } from "../lib/validation.mjs";

const router = express.Router();
const MAX_LIMIT = 500;

// Express 4 does not forward rejected promises to the error handler.
const wrap = (fn) => (req, res, next) => fn(req, res, next).catch(next);
const records = () => getDb().collection("records");

// List records (bounded, so a large collection cannot exhaust memory).
router.get(
  "/",
  wrap(async (req, res) => {
    const limit = Math.min(Number.parseInt(req.query.limit, 10) || 100, MAX_LIMIT);
    const results = await records().find({}).sort({ _id: 1 }).limit(limit).toArray();
    res.status(200).json(results);
  })
);

router.get(
  "/:id",
  wrap(async (req, res) => {
    const result = await records().findOne({ _id: parseObjectId(req.params.id) });
    if (!result) throw new HttpError(404, "record not found");
    res.status(200).json(result);
  })
);

router.post(
  "/",
  wrap(async (req, res) => {
    const doc = { ...validateRecord(req.body), createdAt: new Date(), updatedAt: new Date() };
    const result = await records().insertOne(doc);
    res.status(201).json({ _id: result.insertedId, ...doc });
  })
);

router.patch(
  "/:id",
  wrap(async (req, res) => {
    const _id = parseObjectId(req.params.id);
    const update = { ...validateRecord(req.body, { partial: true }), updatedAt: new Date() };
    const result = await records().findOneAndUpdate(
      { _id },
      { $set: update },
      { returnDocument: "after" }
    );
    if (!result) throw new HttpError(404, "record not found");
    res.status(200).json(result);
  })
);

router.delete(
  "/:id",
  wrap(async (req, res) => {
    const result = await records().deleteOne({ _id: parseObjectId(req.params.id) });
    if (result.deletedCount === 0) throw new HttpError(404, "record not found");
    res.status(204).end();
  })
);

export default router;
