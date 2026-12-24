import { QueryClient } from "@tanstack/react-query";
import { createRouter } from "@tanstack/react-router";
import { routeTree } from "./routeTree.gen";

export const getRouter = () => {
  const queryClient = new QueryClient();

  const router = createRouter({
    routeTree,
    context: { queryClient },
    scrollRestoration: true,
    // The public pages scroll inside their own box, not the window.
    scrollToTopSelectors: ['[data-scroll-restoration-id="content-page"]'],
    defaultPreloadStaleTime: 0,
  });

  return router;
};
