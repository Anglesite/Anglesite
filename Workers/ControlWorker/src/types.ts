export interface StartBody {
  siteID: string;
  gitRemote: string;
  gitRef: string;
  token: string;
}

export interface StopBody {
  siteID: string;
  /** The token of the start to stop. Without it, whatever runs for the site is stopped. */
  token?: string;
}

export interface StatusBody {
  siteID: string;
}

export interface StartResponse {
  previewURL: string;
  mcpURL: string;
}

export interface StatusResponse {
  siteID: string;
  previewReady: boolean;
  mcpReady: boolean;
}
