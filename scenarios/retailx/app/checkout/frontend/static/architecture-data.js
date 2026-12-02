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
      {label: "6 · Human approves", text: "A person reviews the proposed change back to the fast service and approves the specific action in the agent.", focus: ["sre", "web"]},
      {label: "7 · Recover", text: "After approval, the agent can send Belgian price checks back to the fast service. New checkouts and settled actions are needed to confirm recovery.", focus: ["sre", "web", "belgium", "prices", "telemetry", "monitor"]}
    ],
    service: [
      {label: "Overview", text: "The price service shared by both countries stops. The checkout page still opens, but purchases cannot be completed.", focus: ["web", "belgium", "netherlands", "prices"]},
      {label: "1 · Normal day", text: "Both countries use the fast price service. Azure Monitor records how their checkouts are performing.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices", "telemetry", "monitor"]},
      {label: "2 · Change", text: "The presenter uses Azure Arc to stop the shared price service. The machine and checkout page remain available.", focus: ["arc", "guest", "prices"]},
      {label: "3 · Impact", text: "Belgian and Dutch checkouts fail because prices cannot be checked. The basket stays on screen so the customer can retry.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices"]},
      {label: "4 · Detect", text: "Azure Monitor can alert on failed checkouts. Azure Arc also provides separate information about the price service.", focus: ["web", "telemetry", "monitor", "alert", "arc", "prices"]},
      {label: "5 · Investigate", text: "The SRE Agent can investigate whether the shared price service caused the failures. A running machine does not guarantee its service is working.", focus: ["monitor", "alert", "sre", "arc", "prices"]},
      {label: "6 · Human approves", text: "A person reviews and approves the specific action to restart the price service using Azure Arc.", focus: ["sre", "approve", "arc"]},
      {label: "7 · Recover", text: "After approval, the agent can start the service through Arc. Confirm the service action completed and try new checkouts in both countries.", focus: ["sre", "approve", "arc", "guest", "prices", "belgium", "netherlands", "web"]}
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
        {id: "sre", x: 470, y: 280, label: "Azure SRE Agent", sub: "Investigates issues", detail: "When deployed and running, the agent can investigate an alert and suggest a repair. A person must review and approve the specific repair action. This picture does not show whether the agent is installed, running or investigating."},
        {id: "arc", x: 695, y: 280, label: "Azure Arc", sub: "Connects the machine", icon: "arc", detail: "When enabled, Azure Arc connects the pretend datacenter machine to Azure so it can be observed and managed. For the service outage, it can carry out the approved repair. This picture cannot show Arc status or approve a repair."}
      ],
      flows: [
        {id: "visit", from: "browser", to: "web", label: "Customer checks out", keys: ["web"], detail: "When the customer presses Pay, the browser sends the purchase to the checkout app. The demo also creates pretend store purchases in the background, but these are not this browser's results."},
        {id: "belgium", from: "web", to: "prices", label: "Belgian price check", keys: ["BE"], bend: -30, detail: "The app asks the selected service for a Belgian price. A successful checkout reports which service was used and how long the price check took. Slowness alone does not establish its cause."},
        {id: "netherlands", from: "web", to: "prices", label: "Dutch price check", keys: ["NL"], bend: 75, detail: "The app asks the selected service for a Dutch price. Each country is checked separately: a Belgian result does not tell us whether Dutch checkouts work."},
        {id: "telemetry", from: "web", to: "monitor", label: "Checkout results", kind: "ops", detail: "The app sends checkout results and timings to Application Insights. Moving lines are only an illustration; they do not prove that data is arriving now."},
        {id: "alert", from: "monitor", to: "sre", label: "Alert and investigate", kind: "ops", detail: "An alert can prompt the SRE Agent to investigate if it is deployed and running. This picture does not show agent activity or whether an alert has arrived."},
        {id: "approve", from: "sre", to: "arc", label: "Approved repair", kind: "ops", detail: "For the service outage, a person must approve the specific repair before Azure Arc can restart the price service. The slow-checkout repair instead changes the Belgian price route. This website cannot approve or perform either repair."},
        {id: "guest", from: "arc", to: "prices", label: "Manage service", kind: "ops", detail: "When Arc is enabled and a person approves the service repair, Arc can send the action to the machine. Confirm the action completed and try new checkouts in both countries; this picture does not show repair status."}
      ]
    };
  }
};
