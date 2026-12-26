// The Stanford Land link in the contents.
document.querySelector('a[href="#stanford-land"]').click();
setTimeout(() => dispatchEvent(new Event('scroll')), 100);
