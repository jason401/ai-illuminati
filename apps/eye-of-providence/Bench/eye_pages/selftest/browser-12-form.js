// The visitor form with the task's values.
const v = { first: 'Jane', last: 'Doe', email: 'jane@example.com', city: 'Palo Alto', zip: '94305' };
for (const id in v) bench.type(document.getElementById(id), v[id]);
bench.type(document.getElementById('state'), 'CA');
document.querySelector('input[name=plan][value=Pro]').click();
document.getElementById('agree').click();
document.getElementById('submit').click();
