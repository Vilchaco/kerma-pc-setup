/**
 * Kerma PC Setup - copias de configuracion de los PCs al Drive de Kerma.
 *
 * Apps Script en la cuenta de Kerma de Fran. Cada noche (04:00, Monterrey) baja del panel
 * (kermasetup.netlify.app) las copias de los PCs que aun no estan en el Drive y las guarda en
 *   PC Backups / <PC> / <PC>_<dia>.zip
 * Una por PC y dia. Si la del dia cambia, se sustituye (la vieja va a la papelera).
 * No borra copias antiguas.
 *
 * Instalacion (una vez):
 *   1. script.google.com > Proyecto nuevo > pega este archivo entero.
 *   2. Configuracion del proyecto (rueda) > Propiedades del script:
 *        BACKUP_KEY = el valor de BACKUP_KEY en Netlify (sitio kermasetup)
 *        FOLDER_ID  = id de la carpeta "PC Backups" del Drive de Kerma
 *   3. Elige la funcion "instalar" y pulsa Ejecutar. Acepta los permisos (Drive y
 *      conexiones externas). Crea la tarea diaria y hace la primera copia.
 *
 * La clave NO va en este archivo: el repositorio es publico.
 */
const PANEL = 'https://kermasetup.netlify.app';

function instalar() {
  ScriptApp.getProjectTriggers()
    .filter((t) => t.getHandlerFunction() === 'copiar')
    .forEach((t) => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger('copiar').timeBased().everyDays(1).atHour(4).inTimezone('America/Monterrey').create();
  copiar();
}

function copiar() {
  const props = PropertiesService.getScriptProperties();
  const key = props.getProperty('BACKUP_KEY');
  const folderId = props.getProperty('FOLDER_ID');
  if (!key || !folderId) throw new Error('Faltan BACKUP_KEY o FOLDER_ID en las propiedades del script');
  const root = DriveApp.getFolderById(folderId);
  const opts = { headers: { 'x-backup-key': key }, muteHttpExceptions: true };

  const res = UrlFetchApp.fetch(PANEL + '/api/backup-feed', opts);
  if (res.getResponseCode() !== 200) throw new Error('Panel: ' + res.getResponseCode() + ' ' + res.getContentText().slice(0, 200));
  const feed = JSON.parse(res.getContentText());

  let nuevas = 0;
  const errores = [];
  for (const b of feed.backups) {
    try {
      const folder = subcarpeta(root, b.id);
      const name = b.id + '_' + b.day + '.zip';
      const viejas = [];
      let igual = false;
      const it = folder.getFilesByName(name);
      while (it.hasNext()) {
        const f = it.next();
        if (f.getDescription() === b.sha) igual = true; else viejas.push(f);
      }
      if (igual) { viejas.forEach((f) => f.setTrashed(true)); continue; }
      const z = UrlFetchApp.fetch(PANEL + '/api/backup-feed?id=' + encodeURIComponent(b.id) + '&day=' + encodeURIComponent(b.day), opts);
      if (z.getResponseCode() !== 200) throw new Error('HTTP ' + z.getResponseCode());
      folder.createFile(z.getBlob().setName(name).setContentType('application/zip')).setDescription(b.sha);
      viejas.forEach((f) => f.setTrashed(true));
      nuevas++;
    } catch (e) {
      errores.push(b.id + ' ' + b.day + ': ' + e.message);
    }
  }
  console.log('Copias nuevas en el Drive: ' + nuevas + (errores.length ? ' · errores: ' + errores.join(' | ') : ''));
  if (errores.length) throw new Error(errores.join(' | '));
}

function subcarpeta(root, name) {
  const it = root.getFoldersByName(name);
  return it.hasNext() ? it.next() : root.createFolder(name);
}
