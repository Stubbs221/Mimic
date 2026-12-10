//
//  tooltip.ts
//  Mimic Web
//
//  Created by Василий Маслов on 15.11.2026.

import tokens from '../Sources/MimicCore/Resources/panel-design-tokens.json';
import {panelIsHidden} from './panel-visibility';

const actions = 'button, a[href], summary, select, input[type=button], input[type=submit], input[type=checkbox], input[type=radio], [role=button], [role=menuitem], [role=tab], [role=switch]';
const targets = '[data-mimic-tooltip]';
const descriptions = new WeakMap<HTMLElement, string>();
const clippedLabels = new WeakMap<HTMLElement, HTMLElement>();

/** Supplies context for an action or the full value of an abbreviated label. */
export function setTooltip(node: HTMLElement, text: string | null | undefined, clippedLabel?: HTMLElement) {
 const message = text?.trim() ?? '';
 if (message) node.dataset.mimicTooltip = message;
 else delete node.dataset.mimicTooltip;
 if (message && clippedLabel) clippedLabels.set(node, clippedLabel);
 else clippedLabels.delete(node);

 const previous = descriptions.get(node);
 const description = node.getAttribute('aria-description');
 if (description && description !== previous) return;
 if (!clippedLabel && message && node.matches(actions) && message !== actionName(node)) {
  node.setAttribute('aria-description', message);
  descriptions.set(node, message);
 } else if (previous) {
  node.removeAttribute('aria-description');
  descriptions.delete(node);
 }
}

function labelText(element: Element) {
 const copy = element.cloneNode(true) as Element;
 copy.querySelectorAll('[aria-hidden=true], [hidden], svg').forEach(node => node.remove());
 return copy.textContent?.trim() ?? '';
}

/** Avoid repeating the accessible name in the description of an annotated control. */
function actionName(node: HTMLElement) {
 const labelledBy = node.getAttribute('aria-labelledby')?.split(/\s+/).map(id => document.getElementById(id)?.textContent?.trim()).filter(Boolean).join(' ');
 const label = node.getAttribute('aria-label')?.trim();
 if (labelledBy || label) return labelledBy || label || '';
 if (node instanceof HTMLInputElement || node instanceof HTMLSelectElement) {
  return Array.from(node.labels ?? [], labelText).filter(Boolean).join(' ') ||
   (node instanceof HTMLInputElement && ['button', 'submit'].includes(node.type) ? node.value : '');
 }
 return labelText(node);
}

function anchorFor(target: EventTarget | null): HTMLElement | null {
 if (!(target instanceof Element) || target.closest('.xterm, [inert]')) return null;
 const hit = target.closest<HTMLElement>(targets);
 if (hit && !hit.closest('[aria-hidden=true]')) return hit;
 const label = target.closest('label');
 return label?.control?.matches(targets) ? label.control : null;
}

function messageFor(node: HTMLElement) {
 const label = clippedLabels.get(node);
 if (label && label.scrollWidth <= label.clientWidth && label.scrollHeight <= label.clientHeight) return '';
 return node.dataset.mimicTooltip ?? '';
}

function rectFor(node: HTMLElement) {
 const rect = node.getBoundingClientRect();
 return node.isConnected && !node.closest('[hidden], [inert]') && rect.width > 0 && rect.height > 0 &&
  rect.right > 0 && rect.left < innerWidth && rect.bottom > 0 && rect.top < innerHeight &&
  getComputedStyle(node).visibility === 'visible' ? rect : null;
}

/** One presentation lives in the active dialog or popover layer for the whole panel. */
export function installTooltips() {
 const bubble = document.createElement('div');
 bubble.className = 'mimic-tooltip';
 bubble.setAttribute('role', 'tooltip');
 bubble.popover = 'manual';

 let anchor: HTMLElement | null = null;
 let hovered: HTMLElement | null = null;
 let timer: number | undefined;
 let shownAtExit = -Infinity;
 let source: 'hover' | 'focus' = 'hover';
 let keyboard = true;
 let pointerPosition: {x: number; y: number} | undefined;
 const visible = () => bubble.matches(':popover-open');
 const cancel = (warm = false) => {
  if (warm && visible() && source === 'hover') shownAtExit = performance.now();
  else if (!warm) shownAtExit = -Infinity;
  window.clearTimeout(timer);
  timer = undefined;
  if (visible()) bubble.hidePopover();
  bubble.getAnimations().forEach(animation => animation.cancel());
  anchor = null;
 };

 function show(target: HTMLElement, animate: boolean) {
  if (anchor !== target || panelIsHidden()) return;
  const bounds = rectFor(target);
  const message = messageFor(target);
  if (!bounds || !message) { cancel(); return; }
  const layer = target.closest('dialog[open], :popover-open') ?? document.body;
  if (bubble.parentNode !== layer) layer.append(bubble);
  if (bubble.textContent !== message) bubble.textContent = message;
  if (!visible()) bubble.showPopover();
  const {width, height} = bubble.getBoundingClientRect();
  const inset = tokens.metrics.spaceMedium;
  const gap = tokens.metrics.tooltipGap;
  const above = bounds.top - height - gap;
  const below = bounds.bottom + gap;
  const preferred = above >= inset || below + height > innerHeight - inset && bounds.top > innerHeight - bounds.bottom ? above : below;
  bubble.style.left = `${Math.max(inset, Math.min(bounds.left + (bounds.width - width) / 2, innerWidth - width - inset))}px`;
  bubble.style.top = `${Math.max(inset, Math.min(preferred, innerHeight - height - inset))}px`;
  if (animate && document.documentElement.dataset.appearance !== 'windows95' &&
      !matchMedia('(prefers-reduced-motion: reduce)').matches) {
   const duration = document.documentElement.dataset.appearance === 'windowsXP' ? tokens.retroMotion.windowsXP.tooltipEnterMs : tokens.motion.feedbackMS;
   bubble.animate([{opacity: 0}, {opacity: 1}], {duration, easing: `cubic-bezier(${tokens.motion.easeOut.join(',')})`});
  }
 }

 function hover(target: HTMLElement | null) {
  if (target === hovered) return;
  hovered = target;
  cancel(true);
  if (!target || !messageFor(target)) return;
  anchor = target;
  source = 'hover';
  if (performance.now() - shownAtExit < tokens.metrics.tooltipWarmMS) show(target, false);
  else timer = window.setTimeout(() => show(target, true), tokens.metrics.tooltipHoverMS);
 }

 const pointerEvent = (event: PointerEvent) => event.pointerType !== 'touch' && !event.buttons;
 const keyboardTooltip = () => source === 'focus' && visible();
 document.addEventListener('pointermove', event => {
  if (!pointerEvent(event)) return;
  const moved = event.clientX !== pointerPosition?.x || event.clientY !== pointerPosition?.y;
  pointerPosition = {x: event.clientX, y: event.clientY};
  // Layout can change the hit target under a stationary pointer while Tab is moving focus.
  if (moved && keyboardTooltip()) {
   cancel();
   hovered = null;
   hover(anchorFor(event.target));
  }
 }, true);
 document.addEventListener('pointerover', event => {
  if (pointerEvent(event) && !keyboardTooltip()) hover(anchorFor(event.target));
 }, true);
 document.addEventListener('pointerout', event => {
  if (!pointerEvent(event)) return;
  if (event.relatedTarget === null) { cancel(); hovered = null; }
  else if (!keyboardTooltip()) hover(anchorFor(event.relatedTarget));
 }, true);
 document.addEventListener('keydown', event => {
  keyboard = true;
  if (event.isComposing) return;
  if (event.key === 'Escape' && visible()) {
   cancel();
   event.preventDefault();
   event.stopImmediatePropagation();
  } else if (['Escape', 'Enter', ' ', 'Tab'].includes(event.key)) cancel();
 }, true);
 document.addEventListener('focusin', event => {
  if (!keyboard || !(event.target instanceof HTMLElement) || !event.target.matches(':focus-visible')) return;
  const next = anchorFor(event.target);
  if (!next || next === anchor && source === 'focus') return;
  cancel();
  hovered = null;
  anchor = next;
  source = 'focus';
  // Popover focus can dispatch a microtask before the browser finishes showing the popover.
  requestAnimationFrame(() => show(next, false));
 }, true);
 document.addEventListener('focusout', () => { if (source === 'focus') cancel(); }, true);
 document.addEventListener('pointerdown', () => { keyboard = false; cancel(); }, true);
 for (const type of ['click', 'dragstart', 'pointercancel', 'scroll'] as const) {
  document.addEventListener(type, () => cancel(), {capture: true, passive: true});
 }
 for (const type of ['blur', 'resize', 'pagehide'] as const) window.addEventListener(type, () => cancel());
 document.addEventListener('visibilitychange', () => { if (panelIsHidden()) cancel(); });
 document.addEventListener('toggle', event => {
  if (event.target !== bubble && anchor && event.target instanceof HTMLElement &&
      (event.target.matches('dialog, [popover]'))) cancel();
 }, true);
 new MutationObserver(() => cancel()).observe(document.documentElement, {attributes: true, attributeFilter: ['data-appearance', 'data-theme']});
 new MutationObserver(records => {
  if (!anchor || records.every(record => bubble.contains(record.target))) return;
  if (!rectFor(anchor)) cancel();
  else if (visible()) show(anchor, false);
 }).observe(document.body, {subtree: true, childList: true, characterData: true, attributes: true,
  attributeFilter: ['hidden', 'inert', 'open', 'aria-label', 'data-mimic-tooltip']});
}
