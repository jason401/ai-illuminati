// SFO → ICN, Jan 15 to Jan 22 2027, search, sort cheapest first, pick the first.
for (const [field, text] of [['from', 'san fran'], ['to', 'incheon']]) {
  bench.type(document.getElementById(field), text);
  document.querySelector('#' + field + 'Sugg button').click();
}
for (const [field, date] of [['depart', '2027-01-15'], ['return', '2027-01-22']]) {
  document.getElementById(field).click();
  document.querySelector('#' + field + 'Cal .next').click();
  document.querySelector('#' + field + 'Cal [data-date="' + date + '"]').click();
}
document.getElementById('search').click();
bench.type(document.getElementById('sort'), 'price');
document.querySelector('#list .flight button').click();
