// Separa produccion de pruebas. Netlify define CONTEXT = production | deploy-preview | branch-deploy | dev.
// Fuera de produccion se usa otro almacen de Blobs y NO se envian avisos reales (Telegram/Slack).
// KERMA_ENV=test fuerza modo pruebas (p. ej. un sitio Netlify aparte como kermamcr, cuyo contexto tambien es production).
export const isProduction = () => {
  if ((process.env.KERMA_ENV || '').trim().toLowerCase() === 'test') return false;
  const ctx = (process.env.CONTEXT || '').trim();
  return ctx === 'production' || ctx === '';  // sin CONTEXT (p. ej. pruebas locales de logica) se trata como produccion
};
export const storeName = () => (isProduction() ? 'kerma-status' : 'kerma-status-test');
export const environmentLabel = () => (isProduction() ? 'production' : 'test');
export const panelUrl = () => (process.env.URL || 'https://kermasetup.netlify.app').replace(/\/$/, '');
