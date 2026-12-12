import BollardCore

/// Synthetic argv only. A failure reports the case number, never any argument text.
func privacyChecks() throws {
  let sensitive = [
    ["node", "server.mjs", "--token", "fixture"],
    ["server", "--API-Key=fixture"],
    ["server", "--clientSecret", "fixture"],
    ["server", "--http-header", "X-Custom: fixture"],
    ["curl", "-u", "fixture:fixture"],
    ["curl", "-H", "X-Fixture: fixture"],
    ["server", "Authorization: Basic fixture"],
    ["server", "Bearer fixture"],
    ["server", "Cookie: example=fixture"],
    ["server", "X-API-Key: fixture"],
    ["server", "key=fixture"],
    ["env", "OPENAI_API_KEY=fixture", "npm", "run", "dev"],
    ["env", "AWS_ACCESS_KEY_ID=fixture", "node", "index.js"],
    ["env", "APP_DATABASE_PASSWORD=fixture", "node", "index.js"],
    ["server", "--url=postgresql://dev:fixture@localhost/db"],
    ["server", "redis://:fixture@localhost:6379"],
    ["server", "https://fixture@localhost/"],
    ["server", "https://localhost/?view=1&access_token=fixture"],
    ["server", "http://localhost/cb?code=fixture"],
    ["server", "http://localhost/#/view?state=fixture"],
    ["server", "http://localhost/cb?code_verifier=fixture"],
    ["server", "http://localhost/?next=%2F%3Fto%256ben%3Dfixture"],
    ["server", "http://localhost/?next=http%3A%2F%2Fdev%3Afixture%40localhost"],
    ["server", "https://localhost/?X-Amz-Signature=fixture"],
    ["java", "-Ddb.password=fixture", "-jar", "web.jar"],
    ["/bin/zsh", "-lc", "exec node server.mjs --auth-token 'fixture'"],
    ["sh", "-c", "export APP_SECRET=fixture && npm run dev"],
    ["python3", "-c", "password = 'fixture'"],
    ["node", "--eval", #"const config = {"apiKey": "fixture"}"#],
    ["node", "-e", "fetch(url, {headers: {Authorization: 'Bearer fixture'}})"],
  ]
  for (index, args) in sensitive.enumerated() {
    guard CommandPrivacy.containsSensitiveArguments(args), !CommandPrivacy.canRemember(args) else {
      throw SafetyError("Credential marker missed in command fixture \(index).")
    }
  }

  let ephemeral = [
    [], [""], ["/bin/sh", "-c", "npm run dev"], ["zsh", "-lc", "exec node index.js"],
    ["node", "-e", "doWork()"], ["/usr/bin/node", "--eval=doWork()"],
    ["env", "PORT=8080", "node", "--eval", "doWork()"],
    ["uv", "run", "python3.13", "-c", "print(2)"], ["python", "-uc", "print(1)"],
    ["ruby", "-e", "puts 1"], ["php", "-r", "echo 1;"], ["deno", "eval", "1 + 1"],
    ["server", "first\nsecond"], ["server", "first\rsecond"],
    ["server", String(repeating: "x", count: 4097)],
    ["server"] + Array(repeating: String(repeating: "x", count: 4096), count: 4),
    ["server"] + Array(repeating: "x", count: 256),
  ]
  for (index, args) in ephemeral.enumerated() {
    guard !CommandPrivacy.containsSensitiveArguments(args), !CommandPrivacy.canRemember(args) else {
      throw SafetyError("Persistence-only restriction failed for command fixture \(index).")
    }
  }

  let ordinary = [
    ["node", "server.mjs"], ["node", "/Projects/Tokenizer/server.js", "--port", "4000"],
    ["node", "-r", "dotenv/config", "server.js"], ["npm", "run", "dev"],
    ["npm", "run", "dev", "--", "--host=localhost", "--port=3000"],
    ["python", "-m", "http.server", "8000"], ["python3", "-u", "server.py"],
    ["java", "-jar", "web.jar"], ["vite", "-c", "vite.config.ts"],
    ["env", "NODE_ENV=development", "PORT=3000", "node", "server.js"],
    ["server", "--url=https://localhost/@scope/tokenizer?tab=settings&sort=asc"],
    ["server", "--tokenizer", "demo", "--keyboard=us"], ["server", "--max-tokens=1024"],
  ]
  for (index, args) in ordinary.enumerated() {
    guard !CommandPrivacy.containsSensitiveArguments(args), CommandPrivacy.canRemember(args) else {
      throw SafetyError("Ordinary command fixture \(index) was hidden.")
    }
  }
}
