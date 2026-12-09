import json
import os
import socket
import sqlite3
import subprocess
import sys
import time
from contextlib import closing
from pathlib import Path

GOOGLE = "485bf7d3-0215-45af-87dc-538868000001"
YOUTUBE = "https://www.youtube.com/results?search_query={searchTerms}"
NATIVE_PREFERENCES = Path("/opt/vivaldi/resources/vivaldi/prefs_definitions.json")
SEARCH_PREFS = {
    "guid": "template_url_data",
    "guid_private": "private_template_url_data",
    "guid_search_field": "search_field_emplate_url_data",
    "guid_search_field_private": "private_search_field_template_url_data",
    "guid_speeddials": "speeddials_template_url_data",
    "guid_speeddials_private": "speeddials_private_template_url_data",
    "guid_image": "image_template_url_data",
}


def speed_dial_folders(bookmark):
    if bookmark.get("meta_info", {}).get("Speeddial") == "true":
        yield bookmark
    for child in bookmark.get("children", []):
        yield from speed_dial_folders(child)


def without_stock_web_panels(web_panels, stock_panels):
    elements = []
    for panel in web_panels.get("elements", stock_panels.values()):
        stock = stock_panels.get(panel["id"])
        if stock is None or any(panel.get(key) != stock.get(key) for key in ("url", "title", "mobileMode", "zoom")):
            elements.append(panel)

    retained = {panel["id"] for panel in elements}
    removed = {panel["id"]: panel for panel in web_panels.get("removed_elements", []) if panel["id"] not in retained}
    for identity, panel in stock_panels.items():
        if identity not in retained:
            removed.setdefault(identity, panel)
    return {"elements": elements, "removed_elements": list(removed.values())}


def profile_matches(profile, stock_panels):
    preferences = json.loads((profile / "Preferences").read_text())
    defaults = preferences.get("default_search_provider", {})
    templates = preferences.get("default_search_provider_data", {})
    for key, name in SEARCH_PREFS.items():
        if defaults.get(key) != GOOGLE or templates.get(name, {}).get("synced_guid") != GOOGLE:
            return False
    if templates.get("mirrored_template_url_data", {}).get("synced_guid") != GOOGLE:
        return False
    vivaldi = preferences.get("vivaldi", {})
    web_panels = vivaldi.get("panels", {}).get("web", {})
    expected_web_panels = without_stock_web_panels(web_panels, stock_panels)
    if any(web_panels.get(key) != value for key, value in expected_web_panels.items()):
        return False
    toolbar = vivaldi.get("toolbars", {}).get("panel", [])
    if any(panel["id"] in toolbar for panel in expected_web_panels["removed_elements"]):
        return False
    bookmark_settings = vivaldi.get("bookmarks", {})
    if not bookmark_settings.get("language") or bookmark_settings.get("version") in (None, "", "0"):
        return False
    bookmarks = json.loads((profile / "Bookmarks").read_text())
    if any(next(speed_dial_folders(root), None) is not None for root in bookmarks["roots"].values()):
        return False
    with closing(sqlite3.connect(f"{(profile / 'Web Data').as_uri()}?mode=ro", uri=True)) as database:
        return database.execute(
            """SELECT EXISTS(SELECT 1 FROM keywords WHERE keyword = ? AND url = ? AND is_active != 2)
                   AND EXISTS(SELECT 1 FROM keywords WHERE sync_guid = ? AND is_active = 1)""",
            ("yt", YOUTUBE, GOOGLE),
        ).fetchone()[0] == 1


def configure_native_profile(profile, seed_bookmarks):
    query = """
        (async () => {
            const api = vivaldi.searchEngines;
            const invoke = (method, ...args) => new Promise((resolve, reject) => {
                api[method](...args, result => {
                    const error = chrome.runtime.lastError;
                    if (error) reject(new Error(error.message));
                    else resolve(result);
                });
            });
            const google = GOOGLE_GUID;
            const youtube = YOUTUBE_URL;
            const original = await invoke("getTemplateUrls");
            if (!original.templateUrls.some(engine => engine.guid === google))
                return { error: "Restore Vivaldi's built-in Google search engine before applying this option." };
            let keyword = original.templateUrls.find(engine => engine.keyword === "yt");
            if (keyword && keyword.url !== youtube) {
                if (keyword.readOnly)
                    return { error: "A managed Vivaldi search engine already uses the yt shortcut." };
                const used = new Set(original.templateUrls.map(engine => engine.keyword));
                let suffix = 2;
                while (used.has(`yt-${suffix}`))
                    suffix++;
                await invoke("updateTemplateUrl", {...keyword, keyword: `yt-${suffix}`});
                keyword = undefined;
            }
            if (!keyword) {
                await invoke("addTemplateUrl", {
                    extensionId: "", faviconUrl: "https://www.youtube.com/favicon.ico", guid: "",
                    imagePostParams: "", imageUrl: "", isActive: 0, keyword: "yt", name: "YouTube",
                    postParams: "", prepopulateId: 0, readOnly: false, starterPackId: 0,
                    suggestPostParams: "", suggestUrl: "", url: youtube
                });
            } else if (keyword.isActive === 2) {
                await invoke("setIsActive", keyword.guid, true);
            }
            const types = Object.values(api.DefaultType);
            if (original.defaultSearch !== google)
                await invoke("setDefault", api.DefaultType.DEFAULT_SEARCH, google);
            for (const type of types)
                if (type !== api.DefaultType.DEFAULT_SEARCH && original[type] !== google)
                    await invoke("setDefault", type, google);
            const result = await invoke("getTemplateUrls");
            if (!types.every(type => result[type] === google) ||
                    !result.templateUrls.some(engine => engine.keyword === "yt" && engine.url === youtube && engine.isActive !== 2))
                return { error: "Vivaldi could not apply the requested search defaults and YouTube shortcut." };
            await new Promise(resolve => vivaldi.bookmarksPrivate.updatePartners(resolve));
            if (SEED_BOOKMARKS) {
                const roots = await new Promise(resolve => chrome.bookmarks.getTree(resolve));
                async function hideSpeedDials(node) {
                    if (node.speeddial)
                        await new Promise(resolve => chrome.bookmarks.update(node.id, {speeddial: false}, resolve));
                    for (const child of node.children || [])
                        await hideSpeedDials(child);
                }
                await hideSpeedDials(roots[0]);
            }
            return {};
        })()
    """
    query = (
        query.replace("GOOGLE_GUID", json.dumps(GOOGLE))
        .replace("YOUTUBE_URL", json.dumps(YOUTUBE.replace("{searchTerms}", "%s")))
        .replace("SEED_BOOKMARKS", json.dumps(seed_bookmarks))
    )
    launcher = [
        "/bin/sh", "-c", 'exec 3<&0 4>&1 0</dev/null 1>/dev/null; exec "$@"', "winq4-vivaldi",
        "vivaldi-stable", "--headless", "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
        "--disable-sync", "--disable-gpu", "--disable-dev-shm-usage", "--no-proxy-server",
        "--host-resolver-rules=MAP * ~NOTFOUND", "--remote-debugging-pipe", f"--user-data-dir={profile}", "about:blank",
    ]
    connection, browser_pipe = socket.socketpair()
    with connection, browser_pipe, (profile / "browser.log").open("w+b") as browser_log:
        deadline = time.monotonic() + 20
        with subprocess.Popen(
            launcher,
            stdin=browser_pipe,
            stdout=browser_pipe,
            stderr=browser_log,
            env={**os.environ, "VIVALDI_FFMPEG_AUTO": "0", "XDG_CACHE_HOME": str(profile / "cache")},
        ) as browser:
            browser_pipe.close()
            message_id = 0
            buffer = b""

            def command(method, params=None, session_id=None):
                nonlocal message_id, buffer
                message_id += 1
                request = {"id": message_id, "method": method, "params": params or {}}
                if session_id:
                    request["sessionId"] = session_id
                connection.settimeout(max(deadline - time.monotonic(), 0.01))
                connection.sendall(json.dumps(request).encode() + b"\0")
                while time.monotonic() < deadline:
                    if b"\0" not in buffer:
                        chunk = connection.recv(65536)
                        if not chunk:
                            break
                        buffer += chunk
                        continue
                    line, buffer = buffer.split(b"\0", 1)
                    message = json.loads(line)
                    if message.get("id") == message_id:
                        if "error" in message:
                            raise ValueError(message["error"]["message"])
                        return message["result"]
                raise TimeoutError("The temporary Vivaldi session stopped responding.")

            try:
                while time.monotonic() < deadline:
                    targets = command("Target.getTargets")["targetInfos"]
                    target = next((entry for entry in targets if entry["type"] == "app" and entry["url"].endswith("/main.html")), None)
                    if target:
                        break
                    time.sleep(0.1)
                else:
                    raise TimeoutError("Vivaldi's search settings did not start.")
                session = command("Target.attachToTarget", {"targetId": target["targetId"], "flatten": True})["sessionId"]
                while time.monotonic() < deadline:
                    ready = command("Runtime.evaluate", {"expression": "typeof globalThis.vivaldi?.searchEngines === 'object'"}, session)
                    if ready["result"].get("value"):
                        break
                    time.sleep(0.1)
                result = command("Runtime.evaluate", {"expression": query, "awaitPromise": True, "returnByValue": True}, session)
                if "exceptionDetails" in result:
                    raise ValueError(result["exceptionDetails"]["exception"]["description"])
                if error := result["result"]["value"].get("error"):
                    raise ValueError(error)
                if seed_bookmarks:
                    bookmarks = profile / "Default/Bookmarks"
                    while not bookmarks.exists() and time.monotonic() < deadline:
                        time.sleep(0.1)
                command("Browser.close")
                if browser.wait(timeout=10) != 0:
                    raise ChildProcessError("Vivaldi did not finish saving its search settings.")
            except (OSError, subprocess.SubprocessError):
                browser_log.seek(-min(browser_log.tell(), 4096), os.SEEK_CUR)
                diagnostics = browser_log.read().decode(errors="replace").strip().splitlines()
                if diagnostics:
                    raise ValueError("Vivaldi's temporary profile failed: " + diagnostics[-1]) from None
                raise
            finally:
                if browser.poll() is None:
                    browser.kill()


try:
    action, directory, *arguments = sys.argv[1:]
    source = Path(directory)
    if (source.parent / "SingletonLock").is_symlink():
        sys.exit("Close Vivaldi before changing its profile preferences.")
    stock_elements = json.loads(NATIVE_PREFERENCES.read_text())["vivaldi"]["panels"]["web"]["elements"]["default"]
    stock_panels = {panel["id"]: panel for panel in stock_elements}
    if action == "inspect":
        initialized = all((source / name).is_file() for name in ("Preferences", "Bookmarks", "Web Data"))
        print("matching" if initialized and profile_matches(source, stock_panels) else "different")
    else:
        stage = Path(arguments[0])
        staged_profile = stage / "Default"
        staged_profile.mkdir(mode=0o700)
        web_panels = {}
        if source.joinpath("Preferences").exists():
            preferences = json.loads((source / "Preferences").read_text())
            search = {"default_search_provider", "default_search_provider_data"}
            staging_preferences = {key: preferences[key] for key in search & preferences.keys()}
            language = preferences.get("vivaldi", {}).get("bookmarks", {}).get("language")
            web_panels = preferences.get("vivaldi", {}).get("panels", {}).get("web", {})
            if language:
                staging_preferences["vivaldi"] = {"bookmarks": {"language": language}}
            (staged_profile / "Preferences").write_text(json.dumps(staging_preferences))
        if (source / "Web Data").exists():
            with closing(sqlite3.connect(f"{(source / 'Web Data').as_uri()}?mode=ro", uri=True)) as database:
                with closing(sqlite3.connect(staged_profile / "Web Data")) as staging_database:
                    database.backup(staging_database)
        if (source.parent / "Local State").exists():
            local = json.loads((source.parent / "Local State").read_text())
            if "os_crypt" in local:
                (stage / "Local State").write_text(json.dumps({"os_crypt": local["os_crypt"]}))
        bookmarks_path = source / "Bookmarks"
        seed_bookmarks = not bookmarks_path.exists()
        configure_native_profile(stage, seed_bookmarks)
        bookmarks = json.loads(((staged_profile / "Bookmarks") if seed_bookmarks else bookmarks_path).read_text())
        for root in bookmarks["roots"].values():
            for folder in speed_dial_folders(root):
                del folder["meta_info"]["Speeddial"]
        (staged_profile / "Bookmarks").write_text(json.dumps(bookmarks, ensure_ascii=False))
        staged_preferences_path = staged_profile / "Preferences"
        staged_preferences = json.loads(staged_preferences_path.read_text())
        staged_vivaldi = staged_preferences["vivaldi"]
        clean_web_panels = without_stock_web_panels(web_panels, stock_panels)
        staged_vivaldi.setdefault("panels", {}).setdefault("web", {}).update(clean_web_panels)
        toolbar = staged_vivaldi.get("toolbars", {}).get("panel", [])
        if toolbar:
            removed_ids = {panel["id"] for panel in clean_web_panels["removed_elements"]}
            staged_vivaldi["toolbars"]["panel"] = [item for item in toolbar if item not in removed_ids]
        staged_preferences_path.write_text(json.dumps(staged_preferences, ensure_ascii=False))
        if not profile_matches(staged_profile, stock_panels):
            raise ValueError("Vivaldi's saved profile did not match the requested settings.")
except (OSError, ValueError, KeyError, sqlite3.Error, subprocess.SubprocessError) as error:
    sys.exit(str(error))
