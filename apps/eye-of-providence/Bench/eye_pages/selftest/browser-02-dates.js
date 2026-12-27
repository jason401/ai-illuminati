// San Jose → Narita, Feb 3 to Feb 6 2027, search: two months ahead in the calendar.
for (const [field, text] of [['from', 'SJC'], ['to', 'narita']]) {
  bench.type(document.getElementById(field), text);
  document.querySelector('#' + field + 'Sugg button').click();
}
for (const [field, date] of [['depart', '2027-02-03'], ['return', '2027-02-06']]) {
  document.getElementById(field).click();
  document.querySelector('#' + field + 'Cal .next').click();
  document.querySelector('#' + field + 'Cal .next').click();
  document.querySelector('#' + field + 'Cal [data-date="' + date + '"]').click();
}
document.getElementById('search').click();
