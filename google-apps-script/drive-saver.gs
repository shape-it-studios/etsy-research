// Shape It Studios: saves Template Builder files into Google Drive.
// Deploy: Deploy > New deployment > Web app; Execute as: Me; Who has access: Anyone.
// Files go into New Templates / <theme> / <template name> / ... ; a file with the same name is replaced.
const SECRET = 'PASTE_SECRET_HERE'; // the real value is in Supabase: app_settings.drive_secret
const ROOT = '1bR30vdwoqvdUdSaY0y7QSI_HOTpRaXtp'; // New Templates (shared with shapeitstudios)

function doPost(e) {
  try {
    const b = JSON.parse(e.postData.contents);
    if (b.secret !== SECRET) return out({ error: 'forbidden' });
    let folder = DriveApp.getFolderById(ROOT);
    String(b.path || '').split('/').map(s => s.trim()).filter(Boolean).forEach(part => {
      const found = folder.getFoldersByName(part);
      folder = found.hasNext() ? found.next() : folder.createFolder(part);
    });
    const old = folder.getFilesByName(b.name);
    while (old.hasNext()) { try { old.next().setTrashed(true); } catch (err) {} }
    const file = folder.createFile(Utilities.newBlob(Utilities.base64Decode(b.data), b.mimeType, b.name));
    return out({ ok: true, id: file.getId(), folder: folder.getUrl() });
  } catch (err) {
    return out({ error: String(err) });
  }
}

// Run this once from the editor (select "authorize" and press Run) to grant Drive access.
function authorize() { Logger.log(DriveApp.getFolderById(ROOT).getName()); }

function out(o) { return ContentService.createTextOutput(JSON.stringify(o)).setMimeType(ContentService.MimeType.JSON); }
