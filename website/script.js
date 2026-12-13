// Progressive enhancements. The framework overview and code stay readable without JS.
const announcement = document.querySelector("#site-announcement");
document.querySelectorAll("[data-copy]").forEach((button) => {
  button.hidden = false;
  const original = button.innerHTML;
  let resetTimer;
  button.addEventListener("click", async () => {
    const code = document.getElementById(button.dataset.copy);
    try {
      await navigator.clipboard.writeText(code.textContent);
      button.textContent = "Copied ✓";
      announcement.textContent = "Code copied to clipboard.";
    } catch {
      const range = document.createRange();
      range.selectNodeContents(code);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      button.textContent = "Selected";
      announcement.textContent =
        "Copy is unavailable. The code is selected; use your keyboard to copy it.";
    }
    clearTimeout(resetTimer);
    resetTimer = setTimeout(() => {
      button.innerHTML = original;
    }, 2200);
  });
});

const tabs = [...document.querySelectorAll("[data-panel]")];
const panels = [...document.querySelectorAll(".tour-panel")];
document.querySelector(".tour-tabs").setAttribute("role", "tablist");
tabs.forEach((tab, index) => {
  tab.id = `tour-tab-${index}`;
  tab.setAttribute("role", "tab");
  tab.setAttribute("aria-controls", tab.dataset.panel);
  const panel = document.getElementById(tab.dataset.panel);
  panel.setAttribute("role", "tabpanel");
  panel.setAttribute("aria-labelledby", tab.id);
  tab.addEventListener("click", (event) => {
    event.preventDefault();
    selectTab(index);
  });
  tab.addEventListener("keydown", (event) => {
    let next;
    if (event.key === "ArrowRight") next = (index + 1) % tabs.length;
    if (event.key === "ArrowLeft")
      next = (index - 1 + tabs.length) % tabs.length;
    if (event.key === "Home") next = 0;
    if (event.key === "End") next = tabs.length - 1;
    if (next !== undefined) {
      event.preventDefault();
      selectTab(next);
      tabs[next].focus();
    }
  });
});
function selectTab(index) {
  tabs.forEach((tab, i) => {
    tab.setAttribute("aria-selected", String(index === i));
    tab.tabIndex = index === i ? 0 : -1;
  });
  panels.forEach((panel, i) => {
    panel.hidden = i !== index;
  });
}
const linkedTab = tabs.findIndex(
  (tab) => `#${tab.dataset.panel}` === location.hash,
);
selectTab(linkedTab >= 0 ? linkedTab : 0);
window.addEventListener("hashchange", () => {
  const index = tabs.findIndex(
    (tab) => `#${tab.dataset.panel}` === location.hash,
  );
  if (index >= 0) selectTab(index);
});

// Both panes represent the same account. Only the downloaded app uses PubSub.
const stages = ["Backlog", "In progress", "Done"];
const initialIssues = [
  ["Add keyboard shortcuts", 0],
  ["Preview file uploads", 0],
  ["Design the sign-in form", 1],
  ["Ship the first migration", 2],
];
const board = document.querySelector("#board");
const mirror = document.querySelector("#mirror");
const reset = document.querySelector("#reset-demo");
const dialog = document.querySelector("#issue-dialog");
const issueTitle = document.querySelector("#issue-title");
const boardStatus = document.querySelector("#board-status");
let issues;
let dragged;

function node(tag, className, text) {
  const element = document.createElement(tag);
  element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}

function move(issue, stage, pane) {
  if (issue.stage === stage) return;
  issue.stage = stage;
  renderBoard(issue);
  boardStatus.textContent = issue.id + " moved to " + stages[stage] + " in both windows.";
  if (pane) pane.querySelector("#" + pane.id + issue.id).focus({ preventScroll: true });
}

function ticket(issue, pane, changed) {
  const card = node("div", "ticket");
  card.classList.toggle("changed", changed === issue);
  const title = node("strong", "", issue.title);
  const select = node("select", "");
  select.id = pane.id + issue.id;
  select.setAttribute("aria-label", "Status of " + issue.title);
  for (const stage of stages) select.add(new Option(stage));
  select.selectedIndex = issue.stage;
  select.addEventListener("change", () => move(issue, select.selectedIndex, pane));
  card.append(node("small", "", issue.id), title, select);
  if (pane === board) {
    card.draggable = true;
    card.addEventListener("dragstart", (event) => {
      dragged = issue;
      event.dataTransfer.setData("text/plain", issue.id);
      event.dataTransfer.effectAllowed = "move";
    });
  }
  return card;
}

const quickForm = document.querySelector("#quick-form");
const quickList = document.querySelector("#quick-issues");
const quickTitle = quickForm.querySelector("input");

function addIssue(title) {
  const issue = { title, stage: 0, id: "PRC-" + (101 + issues.length) };
  issues.unshift(issue);
  renderBoard(issue);
  boardStatus.textContent = issue.id + " added to both windows.";
}

quickForm.hidden = false;
quickTitle.addEventListener("input", () => quickTitle.setCustomValidity(""));
quickForm.addEventListener("submit", (event) => {
  event.preventDefault();
  const title = quickTitle.value.trim();
  if (!title) {
    quickTitle.setCustomValidity("Enter an issue title.");
    quickTitle.reportValidity();
    return;
  }
  addIssue(title);
  quickTitle.value = "";
  quickList.scrollTop = 0;
  quickTitle.focus();
});

function renderBoard(changed) {
  quickList.replaceChildren();
  for (const issue of issues) {
    const row = node("li", "");
    row.append(node("span", "", issue.title), node("small", "", stages[issue.stage]));
    quickList.append(row);
  }
  board.replaceChildren();
  mirror.replaceChildren();
  stages.forEach((stage, index) => {
    const column = node("div", "lane");
    const rows = issues.filter((issue) => issue.stage === index);
    column.append(node("h3", "", stage + " · " + rows.length));
    for (const issue of rows) column.append(ticket(issue, board, changed));
    column.addEventListener("dragover", (event) => {
      if (!dragged) return;
      event.preventDefault();
      column.classList.add("target");
    });
    column.addEventListener("dragleave", (event) => {
      if (!column.contains(event.relatedTarget)) column.classList.remove("target");
    });
    column.addEventListener("drop", (event) => {
      if (!dragged) return;
      event.preventDefault();
      column.classList.remove("target");
      move(dragged, index);
      dragged = null;
    });
    board.append(column);
  });
  for (const issue of issues) mirror.append(ticket(issue, mirror, changed));
}

board.addEventListener("dragend", () => {
  dragged = null;
  board.querySelectorAll(".target").forEach((lane) => lane.classList.remove("target"));
});
document.querySelector("#new-ticket").addEventListener("click", () => {
  dialog.showModal();
  issueTitle.focus();
});
dialog.querySelector(".dialog-close").addEventListener("click", () => dialog.close());
issueTitle.addEventListener("input", () => issueTitle.setCustomValidity(""));
dialog.querySelector("form").addEventListener("submit", (event) => {
  event.preventDefault();
  const title = issueTitle.value.trim();
  if (!title) {
    issueTitle.setCustomValidity("Enter an issue title.");
    issueTitle.reportValidity();
    return;
  }
  addIssue(title);
  dialog.close();
});
dialog.addEventListener("close", () => {
  issueTitle.value = "";
  issueTitle.setCustomValidity("");
});
function resetBoard() {
  issues = initialIssues.map(([title, stage], index) => ({ title, stage, id: "PRC-" + (101 + index) }));
  renderBoard();
}
reset.addEventListener("click", () => {
  resetBoard();
  boardStatus.textContent = "Board reset. Drag a ticket or use its status menu.";
});
resetBoard();
document.querySelector(".perch-foot").hidden = false;
document.querySelector(".perch").hidden = false;
