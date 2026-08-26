"use strict";

const fs = require("fs");
const path = require("path");
const crypto = require("crypto");

const workdir = process.env.INOKU_REGISTRY_WORKDIR || process.cwd();
const filename = process.env.INOKU_REGISTRY_ENROLLMENT_CODES_FILE || path.join(workdir, "enrollment-codes.sha256");
const code = crypto.randomBytes(18).toString("base64url").match(/.{1,6}/g).join("-");
const digest = crypto.createHash("sha256").update(code).digest("hex");

fs.mkdirSync(path.dirname(filename), { recursive: true, mode: 0o700 });
fs.appendFileSync(filename, `${digest}\n`, { mode: 0o600 });
fs.chmodSync(filename, 0o600);

console.log(code);
