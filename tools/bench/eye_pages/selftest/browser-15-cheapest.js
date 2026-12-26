// "usb-c hub", cheapest first, open it.
bench.type(document.getElementById('q'), 'usb-c hub');
document.getElementById('go').click();
bench.type(document.getElementById('sort'), 'price-asc');
document.querySelector('#hits .hit a').click();
