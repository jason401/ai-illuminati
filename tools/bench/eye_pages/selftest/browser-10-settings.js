// Dark mode on, volume 30 typed into its number field, save.
document.querySelector('[data-pane="display"]').click();
document.getElementById('dark').click();
document.querySelector('[data-pane="sound"]').click();
bench.type(document.getElementById('volumeNum'), '30');
document.getElementById('save').click();
