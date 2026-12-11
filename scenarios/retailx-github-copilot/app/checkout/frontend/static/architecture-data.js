"use strict";
window.architectureModel = {
  assets: "/",
  evidence: {web: "Checkout app", BE: "Belgian price check", NL: "Dutch price check"},
  walkthroughs: {
    latency: [
      {label: "Overview", text: "A change sends Belgian price checks to a slower service. Dutch checkouts continue using the fast service.", focus: ["web", "belgium", "netherlands", "prices"]},
      {label: "1 · Normal day", text: "Both countries use the fast price service. Azure Monitor records how their checkouts are performing.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices", "telemetry", "monitor"]},
      {label: "2 · Change", text: "A recorded change sends Belgian price checks to the legacy gateway: a pretend older service that is deliberately slow.", focus: ["web", "belgium", "prices"]},
      {label: "3 · Impact", text: "Belgian customers wait about two seconds, but can still pay. Dutch checkouts stay fast.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices"]},
      {label: "4 · Detect", text: "Azure Monitor can raise an alert when successful Belgian checkouts are slow. This can take a few minutes.", focus: ["web", "telemetry", "monitor", "alert"]},
      {label: "5 · Investigate", text: "The SRE Agent can investigate why Belgium is slow and compare it with the Netherlands.", focus: ["monitor", "alert", "sre", "web", "belgium"]},
      {label: "6 · Human handoff", text: "A person reviews the SRE issue and manually assigns GitHub Copilot. SRE does not directly repair the route.", focus: ["sre", "issue", "github"]},
      {label: "7 · Review the fix", text: "Copilot proposes a route change. A person reviews its test evidence and approves the pull request and deployment.", focus: ["github", "web"]},
      {label: "8 · Recover", text: "After release, new Belgian and Dutch checkouts and the original alert establish whether recovery occurred.", focus: ["web", "belgium", "netherlands", "prices", "telemetry", "monitor"]}
    ]
  },
  async load() {
    return {
      caption: "This demo connects a checkout app in Azure to a pretend store datacenter. The datacenter is also in Azure; this is not a real on-premises connection.",
      nodes: [
        {id: "browser", x: 20, y: 45, label: "Customer's browser", sub: "Belgium / Netherlands", detail: "This is the checkout page the customer uses. Purchases and payments are pretend. This view only shows what has been observed in this browser; opening it does not make a purchase."},
        {id: "web", x: 245, y: 45, label: "Azure App Service", sub: "Checkout app", icon: "app-service", keys: ["web"], detail: "The checkout app receives the purchase and asks for a price using the route set for that country. The page can be reachable even when the price service is not working."},
        {id: "prices", x: 695, y: 45, label: "Azure Virtual Machine", sub: "Pretend datacenter", icon: "vm", keys: ["BE", "NL"], detail: "This machine represents a retailer's datacenter, but runs in Azure. It hosts a fast price service and a deliberately slow pretend legacy service. A failed price check does not by itself tell us why it failed."},
        {id: "monitor", x: 245, y: 280, label: "Azure Monitor", sub: "Checks and alerts", icon: "monitor", detail: "Application Insights records checkout results and timing. Azure Monitor can use these records to alert on slow or failed checkouts. Arc can provide separate machine information. This picture does not show live Monitor data."},
        {id: "sre", x: 470, y: 280, label: "Azure SRE Agent", sub: "Investigates issues", detail: "The agent investigates the alert and can request approval to create an issue. It does not directly repair the Belgian route in this scenario. This picture does not show agent status."},
        {id: "arc", x: 695, y: 280, label: "Azure Arc", sub: "Connects the machine", icon: "arc", detail: "When enabled, Azure Arc connects the pretend datacenter machine to Azure so it can be observed and managed. This picture cannot show its current status."},
        {id: "github", x: 470, y: 520, label: "GitHub Copilot", sub: "Proposes a fix", detail: "A person reviews the incident issue and assigns Copilot. The proposed pull request needs test evidence, human review and a gated deployment. This illustration does not show live GitHub activity."}
      ],
      flows: [
        {id: "visit", from: "browser", to: "web", label: "Customer checks out", keys: ["web"], detail: "When the customer presses Pay, the browser sends the purchase to the checkout app. The demo also creates pretend store purchases in the background, but these are not this browser's results."},
        {id: "belgium", from: "web", to: "prices", label: "Belgian price check", keys: ["BE"], bend: -30, detail: "The app asks the selected service for a Belgian price. A successful checkout reports which service was used and how long the price check took. Slowness alone does not establish its cause."},
        {id: "netherlands", from: "web", to: "prices", label: "Dutch price check", keys: ["NL"], bend: 75, detail: "The app asks the selected service for a Dutch price. Each country is checked separately: a Belgian result does not tell us whether Dutch checkouts work."},
        {id: "telemetry", from: "web", to: "monitor", label: "Checkout results", kind: "ops", detail: "The app sends checkout results and timings to Application Insights. Moving lines are only an illustration; they do not prove that data is arriving now."},
        {id: "alert", from: "monitor", to: "sre", label: "Alert and investigate", kind: "ops", detail: "An alert can prompt the SRE Agent to investigate if it is deployed and running. This picture does not show agent activity or whether an alert has arrived."},
        {id: "issue", from: "sre", to: "github", label: "Issue and handoff", kind: "ops", detail: "The agent requests approval to create an issue. A person reviews it and manually assigns Copilot; issue creation does not start the coding agent."},
        {id: "guest", from: "arc", to: "prices", label: "Connect machine", kind: "ops", detail: "Arc connects the simulated datacenter machine. Its presence does not prove that the price service is healthy."}
      ]
    };
  }
};
