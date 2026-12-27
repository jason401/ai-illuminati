// Search Ginzton with Return, open the lab (not the ad, the history or the biography).
const q = document.getElementById('q');
bench.type(q, 'Ginzton');
q.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
document.querySelector('.hit[data-id="ginzton-lab"] a').click();
