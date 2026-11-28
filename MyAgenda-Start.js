// MyAgenda – automatischer Starter für Scriptable
const fm = FileManager.local();
const cache = fm.joinPath(fm.documentsDirectory(), "MyAgenda-runtime.txt");
const url = "https://raw.githubusercontent.com/scheurermarc77-spec/MyAgenda/main/MyAgenda.js";
try {
  const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;
  let run;
  try {
    const req = new Request(url + "?v=" + Date.now());
    req.timeoutInterval = 5;
    const source = await req.loadString();
    if (req.response.statusCode !== 200 || !source.startsWith("// MyAgenda") || !source.includes("Script.complete()")) throw new Error("Ungültiger Programmcode");
    run = new AsyncFunction(source);
    fm.writeString(cache, source);
  } catch (err) {
    if (!fm.fileExists(cache)) throw err;
    run = new AsyncFunction(fm.readString(cache));
  }
  await run();
} catch (err) {
  const alert = new Alert();
  alert.title = "MyAgenda";
  alert.message = "Die App konnte nicht geladen werden. " + String(err);
  alert.addAction("OK");
  await alert.presentAlert();
}
Script.complete();
