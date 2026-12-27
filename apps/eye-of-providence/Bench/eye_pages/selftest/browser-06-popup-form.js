// Wait for the pop-up, close it, then subscribe.
setTimeout(() => {
  document.getElementById('close').click();
  bench.type(document.getElementById('email'), 'test@example.com');
  document.getElementById('subscribe').click();
}, 600);
