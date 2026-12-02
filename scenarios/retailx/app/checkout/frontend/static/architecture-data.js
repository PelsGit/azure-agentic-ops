"use strict";
window.architectureModel = {
  assets: "/",
  evidence: {web: "Web till process / route configuration", BE: "Belgium price lookup", NL: "Netherlands price lookup"},
  walkthroughs: {
    latency: [
      {label: "Overview", text: "Belgian checkouts become slow when their price route changes; Dutch checkouts stay fast.", focus: ["web", "belgium", "netherlands", "prices"]},
      {label: "1 · Normal day", text: "Both countries use the fast primary price service and send checkout telemetry to Azure Monitor.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices", "telemetry", "monitor"]},
      {label: "2 · Change", text: "A recorded configuration change sends Belgian price lookups to the slower legacy gateway.", focus: ["web", "belgium", "prices"]},
      {label: "3 · Impact", text: "Belgian customers wait about two seconds; Dutch checkouts remain fast.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices"]},
      {label: "4 · Detect", text: "Checkout telemetry supports the Belgian latency alert. Detection time is not guaranteed.", focus: ["web", "telemetry", "monitor", "alert"]},
      {label: "5 · Investigate", text: "The SRE Agent can investigate the affected country, price dependency and routing change.", focus: ["monitor", "alert", "sre", "web", "belgium"]},
      {label: "6 · Human approves", text: "A person reviews the proposed Belgian route rollback and approves the exact native action card.", focus: ["sre", "web"]},
      {label: "7 · Recover", text: "After approval, the agent can restore the Belgian primary route. Fresh checkout evidence and settled actions are needed to verify recovery.", focus: ["sre", "web", "belgium", "prices", "telemetry", "monitor"]}
    ],
    service: [
      {label: "Overview", text: "A shared price-service outage interrupts checkouts in both countries while the web till remains reachable.", focus: ["web", "belgium", "netherlands", "prices"]},
      {label: "1 · Normal day", text: "Both countries use the fast primary price service and send checkout telemetry to Azure Monitor.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices", "telemetry", "monitor"]},
      {label: "2 · Change", text: "The presenter stops the shared primary price service through Arc; the VM and web till remain available.", focus: ["arc", "guest", "prices"]},
      {label: "3 · Impact", text: "Belgian and Dutch checkouts fail. The till retains the basket so the customer can retry.", focus: ["browser", "visit", "web", "belgium", "netherlands", "prices"]},
      {label: "4 · Detect", text: "Failed checkout telemetry supports the shared availability alert; Arc service observations provide independent evidence.", focus: ["web", "telemetry", "monitor", "alert", "arc", "prices"]},
      {label: "5 · Investigate", text: "The SRE Agent can connect interrupted checkouts to the shared price service. A running VM does not prove its service is healthy.", focus: ["monitor", "alert", "sre", "arc", "prices"]},
      {label: "6 · Human approves", text: "A person reviews and approves the exact native action card for the guarded Arc service repair.", focus: ["sre", "approve", "arc"]},
      {label: "7 · Recover", text: "After approval, the agent can start the service through Arc. Verify the same-run service receipt and fresh successful checkouts in both countries.", focus: ["sre", "approve", "arc", "guest", "prices", "belgium", "netherlands", "web"]}
    ]
  },
  async load() {
    return {
      caption: "Hybrid checkout: an Azure VM simulates on-premises services. Peering is not a VPN. Arc, agents and the read-only Foundry assistant are optional.",
      nodes: [
        {id: "browser", x: 20, y: 45, label: "Demo browser", sub: "BE / NL web till", detail: "Synthetic purchases only. This architecture observes this browser's real checkout results; it does not place orders or poll price services."},
        {id: "web", x: 245, y: 45, label: "Azure App Service", sub: "Checkout API + till", icon: "app-service", keys: ["web"], detail: "The public web till selects PRICE_ROUTE_BE or PRICE_ROUTE_NL. /health reads process/configuration only, not backend availability. A working till does not prove prices are reachable."},
        {id: "prices", x: 695, y: 45, label: "Azure Virtual Machine", sub: "Simulated datacenter", icon: "vm", keys: ["BE", "NL"], detail: "One private VM hosts erp-price-service (primary), legacy-price-gateway (slow), and BE/NL POS simulators. VNet peering joins cloud and simulated datacenter. HTTP 503 indicates the selected price path failed, not a confirmed stopped service."},
        {id: "monitor", x: 245, y: 280, label: "Azure Monitor", sub: "App Insights / logs", icon: "monitor", detail: "Application Insights checkout/dependency spans, Log Analytics, latency alerts and workbooks. Arc deployments also collect guest service evidence. This panel does not query these systems."},
        {id: "sre", x: 470, y: 280, label: "Azure SRE Agent", sub: "Optional / human gated", detail: "Not deployed in AlertsOnly mode. Latency repair restores the Belgian primary route; the service scenario uses a guarded Arc command. Native human approval remains required. The optional GitHub/Copilot code loop retains branch and reviewer gates."},
        {id: "arc", x: 695, y: 280, label: "Azure Arc", sub: "Optional guest control", icon: "arc", detail: "Only WithArc deployments support the guarded service-repair path. Azure Monitor Agent supplies guest evidence. No Arc status, approval or command is available to website visitors. The optional Foundry assistant is separately deployed and read-only, not a checkout dependency."}
      ],
      flows: [
        {id: "visit", from: "browser", to: "web", label: "HTTPS checkout", keys: ["web"], detail: "The web browser calls /checkout. Synthetic POS simulators on the VM also call the public checkout API; they do not supply this browser's evidence."},
        {id: "belgium", from: "web", to: "prices", label: "BE price route", keys: ["BE"], bend: -30, detail: "Belgian requests select primary or legacy from app configuration. A successful checkout reports the actual priceRoute and priceLookupMs. A slow lookup is observed latency, not proof of an NSG or service fault."},
        {id: "netherlands", from: "web", to: "prices", label: "NL price route", keys: ["NL"], bend: 75, detail: "Dutch requests select their own route. Only a checkout for NL establishes NL evidence; a Belgian failure never marks Dutch checkouts failed."},
        {id: "telemetry", from: "web", to: "monitor", label: "Spans / telemetry", kind: "ops", detail: "Checkout API dependency spans and optional browser telemetry feed Application Insights. Animated dashes are illustrative, not live data or confirmed ingestion."},
        {id: "alert", from: "monitor", to: "sre", label: "Alerts / optional SRE", kind: "ops", detail: "Latency alerts support investigation; AlertsOnly omits agents. This diagram does not discover installed optional components or report SRE progress."},
        {id: "approve", from: "sre", to: "arc", label: "Approved guest action", kind: "ops", detail: "WithArc only: a native approval card precedes the guarded service command. Latency routing repair instead changes App Service configuration. This website cannot repair or approve anything."},
        {id: "guest", from: "arc", to: "prices", label: "Guest service action", kind: "ops", detail: "WithArc only: Azure Arc delivers the bounded, approved service action to the VM's guarded controller. Fresh service and BE/NL customer evidence is required before declaring recovery. This diagram does not read command or approval status."}
      ]
    };
  }
};
