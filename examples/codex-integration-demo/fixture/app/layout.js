import "./globals.css";

export const metadata = {
  title: "KokoB Orders",
  description: "Operations dashboard protected by BState during agent changes",
};

export default function RootLayout({ children }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
