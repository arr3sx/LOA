package org.loa;

import java.io.*;
import java.lang.reflect.*;
import java.util.*;

/** Scoped, reversible network policy for the dedicated Linux session UID. */
public final class NetworkPolicy {
    public static void main(String[] args) {
        try { run(args); System.exit(0); }
        catch (Throwable error) { error.printStackTrace(System.err); System.exit(1); }
    }

    private static void addJars(File directory, List<String> paths) {
        File[] files = directory.listFiles();
        if (files == null) return;
        for (File file : files) if (file.isFile() && file.getName().endsWith(".jar")) paths.add(file.getPath());
    }

    private static void run(String[] args) throws Exception {
        if (args.length != 3) throw new IllegalArgumentException("UID grant|restore STATE_FILE required");
        int uid = Integer.parseInt(args[0]);
        if (uid < 60000 || uid >= 65000) throw new IllegalArgumentException("UID is outside the dedicated Linux range");
        File state = new File(args[2]);
        boolean grant = args[1].equals("grant");
        if (!grant && !args[1].equals("restore")) throw new IllegalArgumentException("Invalid action");
        if (!grant && !state.exists()) return;
        ClassLoader loader = NetworkPolicy.class.getClassLoader();
        List<String> jars = new ArrayList<>();
        addJars(new File("/system/framework"), jars);
        File[] modules = new File("/apex").listFiles();
        if (modules != null) for (File module : modules) addJars(new File(module, "javalib"), jars);
        loader = (ClassLoader) Class.forName("dalvik.system.PathClassLoader")
                .getConstructor(String.class, ClassLoader.class).newInstance(String.join(":", jars), loader);
        Class<?> manager = Class.forName("android.net.ConnectivityManager", true, loader);
        Class<?> api = Class.forName("android.net.IConnectivityManager", true, loader);
        Class<?> stub = Class.forName("android.net.IConnectivityManager$Stub", true, loader);
        Class<?> binderClass = Class.forName("android.os.IBinder");
        Object binder = Class.forName("android.os.ServiceManager").getMethod("checkService", String.class)
                .invoke(null, "connectivity");
        if (binder == null) throw new IllegalStateException("Android connectivity service is not ready");
        Object service = stub.getMethod("asInterface", binderClass).invoke(null, binder);
        Method get = api.getMethod("getUidFirewallRule", int.class, int.class);
        Method set = api.getMethod("setUidFirewallRule", int.class, int.class, int.class);
        int allow = manager.getField("FIREWALL_RULE_ALLOW").getInt(null);
        Properties previous = new Properties();
        String boot;
        try (BufferedReader input = new BufferedReader(new FileReader("/proc/sys/kernel/random/boot_id"))) {
            boot = input.readLine();
        }
        String[] chains = {"FIREWALL_CHAIN_DOZABLE", "FIREWALL_CHAIN_POWERSAVE",
                "FIREWALL_CHAIN_RESTRICTED", "FIREWALL_CHAIN_LOW_POWER_STANDBY", "FIREWALL_CHAIN_BACKGROUND"};
        if (grant) {
            if (state.exists()) throw new IllegalStateException("Restore previous policy before granting again");
            previous.setProperty("uid", Integer.toString(uid));
            previous.setProperty("boot", boot);
            for (String name : chains) {
                try {
                    int chain = manager.getField(name).getInt(null);
                    previous.setProperty(Integer.toString(chain), get.invoke(service, chain, uid).toString());
                } catch (NoSuchFieldException unsupported) { /* Not all Android versions have every chain. */ }
            }
            try (FileOutputStream output = new FileOutputStream(state)) { previous.store(output, "LOA Linux UID policy"); }
            for (String key : previous.stringPropertyNames()) {
                if (!key.equals("uid") && !key.equals("boot")) set.invoke(service, Integer.parseInt(key), uid, allow);
            }
        } else {
            try (FileInputStream input = new FileInputStream(state)) { previous.load(input); }
            if (!boot.equals(previous.getProperty("boot", boot))) {
                if (!state.delete()) throw new IOException("Could not remove an old-boot policy snapshot");
                return;
            }
            if (!Integer.toString(uid).equals(previous.getProperty("uid"))) throw new IllegalStateException("UID mismatch");
            for (String key : previous.stringPropertyNames()) {
                if (!key.equals("uid") && !key.equals("boot")) {
                    int chain = Integer.parseInt(key);
                    int desired = Integer.parseInt(previous.getProperty(key));
                    int current = ((Integer) get.invoke(service, chain, uid)).intValue();
                    if (current != desired) set.invoke(service, chain, uid, desired);
                }
            }
            if (!state.delete()) throw new IOException("Could not remove restored policy snapshot");
        }
        System.out.println("LOA: Linux UID network policy " + args[1] + " completed");
    }
}
