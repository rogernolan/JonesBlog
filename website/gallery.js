// The same relative URL works for the hosted blog and its static export.
const galleries = Array.from(document.querySelectorAll('article .photos'));
const params = new URLSearchParams(location.search);

const countryNav = document.querySelector('.blog nav');
if (countryNav) {
    const select = countryNav.querySelector('select');
    const buttons = countryNav.querySelectorAll('button');
    const entries = Array.from(document.querySelectorAll('.entries > section'));
    const tripLink = Array.from(countryNav.querySelectorAll('.trip-links [data-trip]'))
        .find(link => link.dataset.trip === params.get('trip'));
    if (tripLink) {
        countryNav.querySelector('[aria-current]').removeAttribute('aria-current');
        tripLink.setAttribute('aria-current', 'page');
        // The published page starts newest first. Move the trip's entries into reading order.
        const container = document.querySelector('.entries');
        for (const entry of entries) {
            if (entry.dataset.trip === tripLink.dataset.trip) container.prepend(entry);
        }
    }
    function filter(country) {
        for (const entry of entries) {
            entry.hidden = (tripLink && entry.dataset.trip !== tripLink.dataset.trip)
                || (country !== '*' && entry.dataset.country !== country);
        }
        for (const button of buttons) button.setAttribute('aria-pressed', String(button.value === country));
        select.value = country;
    }
    for (const button of buttons) button.addEventListener('click', () => filter(button.value));
    select.addEventListener('change', () => filter(select.value));
    filter('*');
}

function enableMouseDrag(strip, viewer) {
    let drag;
    let suppressClick = false;
    strip.addEventListener('pointerdown', event => {
        suppressClick = false;
        if (event.pointerType !== 'mouse' || event.button !== 0 ||
            strip.scrollWidth <= strip.clientWidth) return;
        drag = {id: event.pointerId, start: event.clientX, left: strip.scrollLeft};
    });
    strip.addEventListener('pointerleave', () => {
        if (!suppressClick) drag = undefined;
    });
    strip.addEventListener('pointermove', event => {
        if (drag?.id !== event.pointerId) return;
        const distance = drag.start - event.clientX;
        if (!suppressClick && Math.abs(distance) < 5) return;
        suppressClick = true;
        strip.setPointerCapture(event.pointerId);
        strip.classList.add('dragging');
        strip.scrollLeft = drag.left + distance;
    });
    function finish(event) {
        if (drag?.id !== event.pointerId) return;
        const start = drag.left;
        drag = undefined;
        if (viewer && suppressClick) {
            const delta = strip.scrollLeft - start;
            const step = Math.abs(delta) >= 30 ? Math.sign(delta) : 0;
            strip.scrollLeft = (Math.round(start / strip.clientWidth) + step) * strip.clientWidth;
        }
        strip.classList.remove('dragging');
    }
    strip.addEventListener('pointerup', finish);
    strip.addEventListener('pointercancel', finish);
    strip.addEventListener('lostpointercapture', finish);
    strip.addEventListener('click', event => {
        if (suppressClick && event.detail) event.stopImmediatePropagation();
    }, true);
}

function showViewer(gallery, index) {
    const slides = Array.from(gallery.children);
    document.title = 'Gallery';
    gallery.className = 'viewer';
    gallery.setAttribute('aria-label', 'Photo gallery');
    const heading = document.createElement('h1');
    heading.textContent = document.title;
    document.body.className = 'gallery-page';
    document.body.replaceChildren(heading, gallery);
    for (const img of gallery.querySelectorAll('img')) img.draggable = false;
    gallery.scrollLeft = index * gallery.clientWidth;
    enableMouseDrag(gallery, true);
    document.addEventListener('keydown', event => {
        if (event.key === 'Escape') window.close();
        if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
        event.preventDefault();
        const current = Math.round(gallery.scrollLeft / gallery.clientWidth);
        slides[current + (event.key === 'ArrowRight' ? 1 : -1)]?.scrollIntoView();
    });
}

const requested = galleries.find(strip => strip.closest('article').id === params.get('gallery'));
const selected = Number(params.get('photo'));
if (requested && Number.isInteger(selected) && selected >= 0 && selected < requested.children.length) {
    showViewer(requested, selected);
} else {
    for (const strip of galleries) {
        strip.setAttribute('role', 'group');
        strip.setAttribute('aria-label', 'Photo gallery');
        new ResizeObserver(() => {
            strip.classList.toggle('can-drag', strip.scrollWidth > strip.clientWidth);
        }).observe(strip);
        enableMouseDrag(strip, false);
        Array.from(strip.querySelectorAll('figure > img')).forEach((img, index) => {
            img.draggable = false;
            img.tabIndex = 0;
            img.setAttribute('role', 'button');
            img.setAttribute('aria-label', 'Enlarge photo ' + (index + 1) + (img.alt ? ': ' + img.alt : ''));
            function openPhoto() {
                const url = new URL(location.href);
                url.hash = '';
                url.searchParams.set('gallery', strip.closest('article').id);
                url.searchParams.set('photo', index);
                window.open(url, '_blank', 'popup,noopener,width=1100,height=800,resizable=yes');
            }
            img.addEventListener('click', openPhoto);
            img.addEventListener('keydown', event => {
                if (event.key === 'Enter' || event.key === ' ') {
                    event.preventDefault();
                    openPhoto();
                }
            });
        });
    }
}
